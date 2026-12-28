#include "setup.h"
#include "host_settings.h"
#include "discovery.h"
#include <QThread>
#include <QApplication>
#include <QRegularExpression>
#include <memory>
#include "settings_io.h"
#include <QComboBox>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QCheckBox>
#include <QScrollArea>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QSpinBox>
#include <QUuid>

Setup::Setup(const Document &document, std::function<void(QByteArray)> update, QWidget *parent)
    : QDialog(parent), doc(document), save(std::move(update)) {
    setObjectName("setup");
    setWindowTitle("Set up desktops");
    resize(760, 580);
    auto panel = new QVBoxLayout(this);
    auto row = new QHBoxLayout;
    panel->addLayout(row, 1);
    auto browser = new QVBoxLayout;
    row->addLayout(browser, 2);
    list = new QListWidget;
    list->setObjectName("profiles");
    browser->addWidget(list);
    connect(list, &QListWidget::currentRowChanged, this, &Setup::load);
    auto buttons = new QHBoxLayout;
    browser->addLayout(buttons);
    auto button = [&](QString caption, QString name, std::function<void()> operation = {}) {
        auto control = new QPushButton(caption);
        control->setObjectName(name);
        control->setAutoDefault(false);
        buttons->addWidget(control);
        if (operation) connect(control, &QPushButton::clicked, this, [this, operation] {
            try { operation(); }
            catch (const QString &error) { status->setText(error); }
        });
        return control;
    };
    button("Add", "add", [this] { list->setCurrentRow(-1); load(-1); host->setFocus(); });
    toggle = button("Remove", "toggle", [this] { visibility(); });
    up = button("Up", "up", [this] { moveBy(-1); });
    down = button("Down", "down", [this] { moveBy(1); });

    form = new QFormLayout;
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    auto scroll = new QScrollArea;
    scroll->setWidgetResizable(true);
    scroll->setFrameShape(QFrame::NoFrame);
    auto inputs = new QWidget;
    inputs->setLayout(form);
    scroll->setWidget(inputs);
    row->addWidget(scroll, 3);
    auto field = [&](QString title, QString name) {
        auto input = new QLineEdit;
        input->setObjectName(name);
        form->addRow(title, input);
        return input;
    };
    auto number = [&](QString title, QString name, int max) {
        auto input = new QSpinBox;
        input->setObjectName(name);
        input->setRange(1, max);
        form->addRow(title, input);
        return input;
    };
    label = field("Name", "label");
    label->setPlaceholderText("Defaults to address");
    host = field("Address", "host");
    kind = new QComboBox;
    kind->setObjectName("kind");
    kind->addItems({"RDP", "Sunshine"});
    form->addRow("Desktop", kind);
    port = number("RDP port", "port", 65535);
    user = field("Username", "username");
    pin = field("Certificate SHA-256", "pin");
    app = field("Sunshine app", "app");
    fps = number("Frames per second", "fps", 65535);
    width = number("Width", "width", 8192);
    height = number("Height", "height", 8192);
    ssh = field("SSH target", "ssh_target");
    display = new QComboBox;
    display->addItems({"Default", "wayland", "x11"});
    form->addRow("Display system", display);
    login = field("Clipboard login", "clipboard_session");
    usage = new QCheckBox("Show host usage over SSH");
    usage->setObjectName("telemetry");
    form->addRow(usage);
    directory = field("Upload folder", "upload_directory");
    directory->setPlaceholderText("~/Downloads");
    wake = field("Wake-on-LAN MAC", "wake_mac");
    wake->setPlaceholderText("02:00:00:00:00:01");
    reconnect = new QComboBox;
    reconnect->setObjectName("auto_reconnect");
    reconnect->addItems({"Use workspace setting", "On", "Off"});
    form->addRow("Auto-reconnect", reconnect);
    for (auto field : QList<QWidget *>{port, width, height, fps, kind, display, reconnect}) {
        field->setFocusPolicy(Qt::StrongFocus);
        field->installEventFilter(this);
    }
    connect(kind, &QComboBox::currentIndexChanged, this, &Setup::protocol);
    status = new QLabel;
    status->setObjectName("setupStatus");
    status->setTextFormat(Qt::PlainText);
    status->setWordWrap(true);
    panel->addWidget(status);
    buttons = new QHBoxLayout;
    panel->addLayout(buttons);
    auto results = new QComboBox;
    results->setObjectName("discovered");
    results->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    results->hide();
    form->addRow(results);
    connect(results, &QComboBox::activated, this, [=, this](int index) {
        auto values = results->itemData(index).toMap();
        list->setCurrentRow(-1);
        load(-1);
        host->setText(values["host"].toString());
        label->setText(values["label"].toString());
        kind->setCurrentIndex(values["sunshine"].toBool());
        if (!kind->currentIndex()) port->setValue(values["port"].toInt());
    });
    auto test = button("Test Connection", "testConnection");
    auto scan = button("Scan", "scan");
    auto start = [=, this](bool searching) {
        auto destination = host->text().trimmed();
        bool sunshine = kind->currentIndex();
        int service = sunshine ? 47989 : port->value();
        auto found = std::make_shared<QList<Profile>>();
        auto message = std::make_shared<QString>();
        auto worker = QThread::create([=] {
            try {
                if (searching) {
                    *found = scanDesktops();
                    *message = found->isEmpty() ? "No advertised desktops. Enter an address manually."
                                                : "Select a discovered desktop to add it.";
                } else *message = testDesktop(destination, service, sunshine);
            } catch (const QString &error) { *message = error; }
        });
        worker->setParent(qApp);
        test->setEnabled(false);
        scan->setEnabled(false);
        status->setText(searching ? "Looking for advertised desktops…" : "Testing connection…");
        connect(worker, &QThread::finished, this, [=, this] {
            test->setEnabled(true);
            scan->setEnabled(true);
            if (!searching && (destination != host->text().trimmed() || sunshine != bool(kind->currentIndex()) ||
                (!sunshine && service != port->value()))) {
                status->setText("Address or service changed. Test again.");
                return;
            }
            status->setText(*message);
            if (!searching) return;
            results->clear();
            for (const auto &p : *found) {
                auto detail = p.app.isEmpty() ? "RDP" : "Sunshine";
                results->addItem(p.label + " · " + detail, QVariantMap{
                    {"host", p.host}, {"port", int(p.port)}, {"label", p.label}, {"sunshine", !p.app.isEmpty()}});
            }
            results->setPlaceholderText("Discovered desktops");
            results->setCurrentIndex(-1);
            results->setVisible(!found->isEmpty());
        });
        connect(worker, &QThread::finished, worker, &QObject::deleteLater);
        worker->start();
    };
    connect(test, &QPushButton::clicked, this, [start] { start(false); });
    connect(scan, &QPushButton::clicked, this, [start] { start(true); });
    buttons->addStretch();
    button("Close", "close", [this] { close(); });
    button("Save Profile", "saveProfile", [this] { saveProfile(); })->setDefault(true);
    refresh(doc.all.isEmpty() ? QString{} : doc.all.first().id);
}

bool Setup::eventFilter(QObject *object, QEvent *event) {
    if (event->type() == QEvent::Wheel && !static_cast<QWidget *>(object)->hasFocus()) {
        event->ignore();
        return true;
    }
    return QDialog::eventFilter(object, event);
}

void Setup::protocol() {
    for (auto widget : QList<QWidget *>{port, user, pin}) form->setRowVisible(widget, !kind->currentIndex());
    for (auto widget : QList<QWidget *>{app, fps}) form->setRowVisible(widget, kind->currentIndex());
}

void Setup::refresh(const QString &selected) {
    QSignalBlocker guard(list);
    list->clear();
    for (const auto &p : doc.all)
        list->addItem(p.label + (doc.hidden.contains(p.id) ? " (removed)" : ""));
    int index = doc.order().indexOf(selected);
    list->setCurrentRow(index);
    load(index);
}

void Setup::load(int index) {
    status->clear();
    toggle->setEnabled(index >= 0);
    up->setEnabled(index > 0);
    down->setEnabled(index >= 0 && index+1 < doc.all.size());
    id = index < 0 ? QString{} : doc.all.at(index).id;
    toggle->setText(doc.hidden.contains(id) ? "Add Back" : "Remove");
    auto p = doc.fields(id);
    auto set = [&](QLineEdit *box, QString name, QString fallback = {}) {
        auto value = p.value(name, fallback).toString();
        box->setMaxLength(qMax(32767, int(value.size())));
        box->setText(value);
    };
    set(label, "label");
    set(host, "host");
    set(user, "username");
    set(pin, "certificate_sha256");
    set(app, "app", "Desktop");
    set(ssh, "ssh_target");
    set(login, "clipboard_session");
    set(directory, "upload_directory");
    set(wake, "wake_mac");
    usage->setChecked(p.value("telemetry").toBool());
    reconnect->setCurrentIndex(!p.contains("auto_reconnect") ? 0 : p.value("auto_reconnect").toBool() ? 1 : 2);
    display->setCurrentIndex(qMax(0, display->findText(p.value("session_type").toString())));
    port->setValue(p.value("port", 3389).toInt());
    width->setValue(p.value("width", 1280).toInt());
    height->setValue(p.value("height", 800).toInt());
    fps->setValue(p.value("fps", 30).toInt());
    kind->setCurrentIndex(p.value("kind") == "moonlight");
    protocol();
}

void Setup::moveBy(int offset) {
    auto order = doc.order();
    int current = order.indexOf(id);
    if (current < 0 || current+offset < 0 || current+offset >= order.size()) return;
    order.move(current, current+offset);
    save(patchSettings(doc.source, "navigator", {{"order", doc.reordered(order)}}));
    refresh(id);
}

void Setup::visibility() {
    auto hidden = doc.hidden;
    if (!hidden.removeAll(id)) hidden << id;
    save(patchSettings(doc.source, "navigator", {{"hidden", hidden}}));
    refresh(id);
}

void Setup::saveProfile() {
    auto address = host->text().trimmed();
    if (address.isEmpty()) throw QString("Enter the address of a desktop.");
    auto key = id.isEmpty() ? QUuid::createUuid().toString(QUuid::WithoutBraces) : id;
    bool stream = kind->currentIndex() == 1;
    auto original = doc.fields(id);
    if (original.contains("kind") && (original.value("kind") == "moonlight") != stream)
        throw QString("Add a new desktop to change the protocol. This keeps the old settings intact.");
    if (!stream && original.contains("certificate_sha256") && pin->text() == original.value("certificate_sha256") &&
        (original.value("host") != address || original.value("port").toInt() != port->value()))
        throw QString("Clear or replace the old fingerprint before changing the RDP destination.");

    QVariantMap values{{"id", key}, {"label", label->text().trimmed().isEmpty() ? address : label->text()},
                       {"kind", stream ? "moonlight" : "rdp"}, {"host", address},
                       {"width", width->value()}, {"height", height->value()}};
    auto optional = [&](QString name, QString text) {
        if (!text.isEmpty()) values[name] = text;
        else if (original.contains(name)) values[name] = QVariant{};
    };
    static const QRegularExpression target(
        R"(^([A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9_][A-Za-z0-9_.-]*\z)");
    static const QRegularExpression session(R"(^[A-Za-z0-9_-]{1,32}\z)");
    if (ssh->text().size() > 512 || (!ssh->text().isEmpty() && !target.match(ssh->text()).hasMatch()))
        throw QString("Enter an SSH host or user@host.");
    if (usage->isChecked() && ssh->text().isEmpty())
        throw QString("Enter an SSH target for host usage.");
    if (usage->isChecked() || original.contains("telemetry")) values["telemetry"] = usage->isChecked();
    if (reconnect->currentIndex()) values["auto_reconnect"] = reconnect->currentIndex() == 1;
    else if (original.contains("auto_reconnect")) values["auto_reconnect"] = QVariant{};
    if (!directory->text().isEmpty() && !validUploadDirectory(directory->text()))
        throw QString("Use a folder such as ~/Downloads or /srv/drop.");
    if (!wake->text().isEmpty() && wakeAddress(wake->text()).isEmpty())
        throw QString("Enter the hardware address of a single network adapter.");
    optional("upload_directory", directory->text());
    optional("wake_mac", wake->text());
    if (!login->text().isEmpty() && (ssh->text().isEmpty() || login->text() == "-" ||
                                     !session.match(login->text()).hasMatch()))
        throw QString("Enter a valid clipboard login and SSH target.");
    optional("ssh_target", ssh->text());
    optional("session_type", display->currentIndex() > 0 ? display->currentText() : QString{});
    optional("clipboard_session", login->text());
    if (stream) {
        values["app"] = app->text();
        values["fps"] = fps->value();
        values["codec"] = "h264";
    } else {
        values["port"] = port->value();
        optional("username", user->text());
        optional("certificate_sha256", pin->text());
    }
    save(patchSettings(doc.source, "tiles", values, key));
    refresh(key);
    status->setText("Profile saved. Connect when the desktop is online.");
}
