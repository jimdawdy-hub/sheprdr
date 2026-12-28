#include "broadcast.h"
#include "tile.h"
#include "session.h"
#include <QApplication>
#include <QCheckBox>
#include <QDBusConnection>
#include <QDialog>
#include <QDialogButtonBox>
#include <QKeyEvent>
#include <QLabel>
#include <QScrollArea>
#include <QVBoxLayout>

Broadcast::Broadcast(QWidget *workspace) : QPushButton("Broadcast…", workspace) {
    setObjectName("broadcast");
    setFocusPolicy(Qt::NoFocus);
    connect(this, &QPushButton::clicked, this, [this] {
        if (recipients.isEmpty()) choose();
        else stop();
    });
    connect(&monitor, &QTimer::timeout, this, [this] { if (!current()) stop(); });
    QDBusConnection::systemBus().connect("org.freedesktop.login1", "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager", "PrepareForSleep", this, SLOT(prepareForSleep(bool)));
}

bool Broadcast::available(Tile *tile) const {
    if (!tile || !tile->session || tile->window() != window() || window()->isMinimized()) return false;
    auto screen = tile->picture();
    return screen->isEnabled() && screen->isVisible() && !screen->visibleRegion().isEmpty();
}

void Broadcast::choose() {
    parentWidget()->setFocus();
    auto dialog = new QDialog(this);
    dialog->setObjectName("chooseDesktops");
    dialog->setWindowTitle("Broadcast input");
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto body = new QVBoxLayout(dialog);
    auto warning = new QLabel("Select at least two visible desktops. Each receives every key and explicit paste, "
                              "including passwords. Click the red banner or press Esc to stop.");
    warning->setWordWrap(true);
    body->addWidget(warning);
    auto scroll = new QScrollArea;
    scroll->setWidgetResizable(true);
    auto list = new QWidget;
    auto rows = new QVBoxLayout(list);
    auto buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto begin = buttons->addButton("Start Broadcast", QDialogButtonBox::AcceptRole);
    begin->setObjectName("start");
    begin->setEnabled(false);
    QList<QPair<QCheckBox *, QPointer<Tile>>> choices;
    for (auto tile : parentWidget()->findChildren<Tile *>()) {
        if (!available(tile)) continue;
        const auto &p = tile->profile;
        auto label = p.label + "  ·  " + p.host + "  ·  " + QString::number(p.port);
        connect(tile->session, &QThread::finished, dialog, &QDialog::reject);
        auto box = new QCheckBox(label.replace("&", "&&"));
        choices.append({box, tile});
        rows->addWidget(box);
        connect(box, &QCheckBox::toggled, dialog, [begin, list] {
            int count = 0;
            for (auto box : list->findChildren<QCheckBox *>()) count += box->isChecked();
            begin->setEnabled(count >= 2);
        });
    }
    if (choices.size() < 2) warning->setText("Connect at least two desktops and make both visible first.");
    rows->addStretch();
    scroll->setWidget(list);
    body->addWidget(scroll);
    body->addWidget(buttons);
    dialog->resize(480, 340);
    connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    connect(buttons, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
    connect(dialog, &QDialog::accepted, this, [this, choices, dialog] {
        QList<QPointer<Tile>> selected;
        for (const auto &[box, tile] : choices)
            if (box->isChecked()) selected << tile;
        dialog->setObjectName({});
        window()->activateWindow();
        QTimer::singleShot(0, this, [this, selected] { start(selected); });
    });
    dialog->open();
}

bool Broadcast::current() const {
    if (recipients.isEmpty()) return false;
    for (auto tile : recipients) if (!available(tile)) return false;
    return true;
}

void Broadcast::start(const QList<QPointer<Tile>> &selection) {
    if (selection.size() < 2) return;
    for (auto tile : selection) if (!available(tile)) return;
    recipients = selection;
    for (auto tile : parentWidget()->findChildren<Tile *>()) {
        desktops << tile;
        tile->setBroadcast(this, recipients.contains(tile));
    }
    setText(QString("Broadcasting to %1 desktops   ·   Esc or click to stop").arg(recipients.size()));
    setStyleSheet("QPushButton { background: #ac1d32; color: white; font-weight: bold; }");
    recipients.first()->picture()->setFocus();
    qApp->installEventFilter(this);
    monitor.start(60);
}

void Broadcast::stop() {
    if (recipients.isEmpty()) return;
    qApp->removeEventFilter(this);
    monitor.stop();
    for (auto tile : std::exchange(recipients, {})) {
        if (!tile || !tile->session) continue;
        for (int code : held) tile->session->send({Input::Key, code});
    }
    held.clear();
    for (auto tile : std::exchange(desktops, {}))
        if (tile) tile->setBroadcast(nullptr, false);
    setStyleSheet({});
    setText("Broadcast…");
    if (window()->isActiveWindow()) parentWidget()->setFocus();
}

void Broadcast::key(const Input &event) {
    if (!current()) return stop();
    if (event.down) held.insert(event.code);
    else if (!held.remove(event.code)) return;
    for (auto tile : recipients) tile->session->send(event);
}

void Broadcast::paste(bool terminal) {
    if (!current()) return stop();
    for (auto tile : recipients) tile->pasteHere(terminal);
}

bool Broadcast::eventFilter(QObject *object, QEvent *event) {
    if (event->type() == QEvent::KeyPress && static_cast<QKeyEvent *>(event)->key() == Qt::Key_Escape) {
        stop();
        return true;
    }
    if (object == window() && event->type() == QEvent::WindowDeactivate) stop();
    if (event->type() == QEvent::FocusIn && qobject_cast<QWidget *>(object)) {
        for (auto tile : recipients) if (tile && object == tile->picture()) return false;
        stop();
    }
    if (event->type() == QEvent::Hide || event->type() == QEvent::EnabledChange) {
        for (auto tile : recipients) {
            if (tile && (object == tile || object == tile->picture())) {
                stop();
                break;
            }
        }
    }
    return false;
}
