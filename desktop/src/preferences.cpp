#include "preferences.h"
#include "document.h"
#include "settings_io.h"
#include <QButtonGroup>
#include <QCheckBox>
#include <QFormLayout>
#include <QLabel>
#include <QLineEdit>
#include <QRadioButton>
#include <QRegularExpression>
#include <QSpinBox>
#include <QTabWidget>
#include <QVBoxLayout>
#include <toml.hpp>
#include <utility>

namespace {
constexpr int maxBytes = 1 << 20;
constexpr auto ctrlAlt = Qt::ControlModifier | Qt::AltModifier;

struct Shortcut {
    QString spelling;
    QKeyCombination keys;
};

Shortcut shortcut(const QString &text) {
    static const QMap<QString, Qt::KeyboardModifier> modifiers{
        {"ctrl", Qt::ControlModifier}, {"control", Qt::ControlModifier}, {"shift", Qt::ShiftModifier},
        {"opt", Qt::AltModifier}, {"option", Qt::AltModifier}, {"alt", Qt::AltModifier},
        {"cmd", Qt::MetaModifier}, {"command", Qt::MetaModifier}, {"meta", Qt::MetaModifier}};
    static const QMap<QString, Qt::Key> named{
        {"enter", Qt::Key_Return}, {"escape", Qt::Key_Escape}, {"space", Qt::Key_Space},
        {"tab", Qt::Key_Tab}, {"left", Qt::Key_Left}, {"right", Qt::Key_Right},
        {"up", Qt::Key_Up}, {"down", Qt::Key_Down}, {"backspace", Qt::Key_Backspace},
        {"delete", Qt::Key_Delete}};

    auto parts = text.toLower().split('+');
    auto last = parts.takeLast().trimmed();
    if (last == "return") last = "enter";
    auto key = named.value(last, Qt::Key_unknown);
    if (last.size() == 1 && QStringLiteral("abcdefghijklmnopqrstuvwxyz0123456789").contains(last))
        key = Qt::Key(last.front().toUpper().unicode());
    if (key == Qt::Key_unknown || parts.isEmpty())
        throw QString("Enter a modifier and a key, for example Ctrl+Alt+Z.");

    Qt::KeyboardModifiers flags;
    for (const auto &part : std::as_const(parts)) {
        const auto modifier = modifiers.value(part.trimmed(), Qt::NoModifier);
        if (!modifier || flags.testFlag(modifier))
            throw QString("Use Ctrl, Alt, Shift or Meta once each in a shortcut.");
        flags |= modifier;
    }
    if (flags == ctrlAlt && (key == Qt::Key_V || key == Qt::Key_P))
        throw QString("Ctrl+Alt+V and Ctrl+Alt+P are reserved for paste.");
    if (flags == (ctrlAlt | Qt::ShiftModifier) && key == Qt::Key_Q)
        throw QString("Ctrl+Alt+Shift+Q is reserved for Moonlight.");

    // Keep the Mac configuration spelling even for shortcuts typed on Linux.
    QStringList canonical;
    for (const auto name : {"ctrl", "opt", "shift", "cmd"})
        if (flags.testFlag(modifiers.value(name))) canonical << name;
    canonical << last;
    return {canonical.join('+'), QKeyCombination(flags, key)};
}

using Settings = QMap<QString, QVariantMap>;

Settings readSettings(const QByteArray &source) {
    toml::table doc;
    try {
        doc = toml::parse(std::string_view(source.constData(), source.size()));
    } catch (const toml::parse_error &error) {
        throw QString("Invalid TOML on line %1.").arg(error.source().begin.line);
    }
    // Older Linux workspaces had a hard-coded shortcut for keyboard release.
    Settings result{
        {"window", {{"zoom_hotkey", "ctrl+opt+z"}, {"number_shortcuts", true},
                    {"mac_hotkey", doc.contains("tiles") ? "ctrl+opt+shift+z" : "ctrl+opt+m"}}},
        {"clipboard", {{"mode", "focused"}, {"max_bytes", maxBytes}}},
        {"cotal", {{"enabled", false}, {"executable", CotalSettings{}.executable}, {"space", CotalSettings{}.space}}}};

    for (auto [section, fields] : result.asKeyValueRange()) {
        const auto table = doc[section.toStdString()];
        if (!table) continue;
        if (!table.is_table()) throw QString("Expected a [%1] table.").arg(section);
        for (auto [key, value] : fields.asKeyValueRange()) {
            const auto node = table[key.toStdString()];
            if (!node) continue;
            if (value.typeId() == QMetaType::QString && node.is_string()) {
                value = QString::fromStdString(node.as_string()->get());
            } else if (value.typeId() == QMetaType::Bool && node.is_boolean()) {
                value = node.as_boolean()->get();
            } else if (value.typeId() == QMetaType::Int && node.is_integer()) {
                const auto bytes = node.as_integer()->get();
                if (bytes < 1 || bytes > maxBytes)
                    throw QString("The clipboard limit must be between 1 and 1048576 bytes.");
                value = int(bytes);
            } else {
                throw QString("Invalid value for %1.%2.").arg(section, key);
            }
        }
    }
    for (const auto field : {"zoom_hotkey", "mac_hotkey"}) {
        auto &value = result["window"][field];
        try { value = shortcut(value.toString()).spelling; }
        catch (const QString &) { /* Keep unsupported text editable. Validate on save. */ }
    }
    auto &keys = result["window"];
    if (!doc["window"]["mac_hotkey"] && keys["mac_hotkey"] == keys["zoom_hotkey"])
        keys["mac_hotkey"] = keys["zoom_hotkey"] == "ctrl+opt+m" ? "ctrl+opt+r" : "ctrl+opt+m";
    return result;
}

void validateKeys(const QVariantMap &window) {
    const auto zoom = parseShortcut(window.value("zoom_hotkey").toString());
    const auto local = parseShortcut(window.value("mac_hotkey").toString());
    if (zoom == local) throw QString("Zoom and Return to Local must use different shortcuts.");
    if (window.value("number_shortcuts").toBool()) {
        for (const auto keys : {zoom, local})
            if (keys.keyboardModifiers() == ctrlAlt && keys.key() >= Qt::Key_1 && keys.key() <= Qt::Key_9)
                throw QString("Turn off number shortcuts before assigning Ctrl+Alt+1 through Ctrl+Alt+9.");
    }
}

QFormLayout *page(QTabWidget *tabs, const QString &title) {
    auto widget = new QWidget;
    auto form = new QFormLayout(widget);
    form->setContentsMargins(16, 16, 16, 16);
    form->setVerticalSpacing(12);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    form->setRowWrapPolicy(QFormLayout::WrapLongRows);
    tabs->addTab(widget, title);
    return form;
}

QLineEdit *field(QFormLayout *form, const QString &label, const QString &name, const QVariant &value) {
    auto input = new QLineEdit(form->parentWidget());
    const auto text = value.toString();
    if (text.size() > input->maxLength()) throw QString("The %1 setting is too long to edit.").arg(label);
    input->setText(text);
    input->setObjectName(name);
    form->addRow(label, input);
    return input;
}

QLabel *note(const QString &text) {
    auto label = new QLabel(text);
    label->setWordWrap(true);
    return label;
}
}

QKeyCombination parseShortcut(const QString &text) {
    return shortcut(text).keys;
}

void CotalSettings::validate() const {
    if (executable.contains(QChar::Null) || !((executable.startsWith('/') && executable.size() > 1) ||
                                              (executable.startsWith("~/") && executable.size() > 2)))
        throw QString("Enter a full path to Cotal, starting with / or ~/.");
    static const QRegularExpression validSpace(R"(\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z)");
    if (!validSpace.match(space).hasMatch()) throw QString("Enter a Cotal space name such as main.");
}

Preferences::Preferences(const QByteArray &source, QWidget *parent)
    : QWidget(parent), original(readSettings(source)) {
    auto layout = new QVBoxLayout(this);
    layout->setContentsMargins(0, 0, 0, 0);
    auto tabs = new QTabWidget;
    layout->addWidget(tabs);

    auto keys = page(tabs, "Keybindings");
    const auto window = original.value("window");
    zoom = field(keys, "Overview / Zoom", "keys.zoom", window.value("zoom_hotkey"));
    local = field(keys, "Return to Local", "keys.mac", window.value("mac_hotkey"));
    keys->addRow(note("Type a shortcut such as Ctrl+Alt+Z. On Linux, opt means Alt and cmd means Meta."));
    numbers = new QCheckBox("Use Ctrl+Alt+1 through Ctrl+Alt+9 to focus desktops");
    numbers->setObjectName("keys.numberShortcuts");
    numbers->setChecked(window.value("number_shortcuts").toBool());
    keys->addRow(numbers);
    auto pending = note("Zoom and number shortcuts apply to the desktop layout controls. Return to Local takes priority.");
    pending->setObjectName("keys.pending");
    keys->addRow(pending);

    auto board = page(tabs, "Clipboard");
    const auto clipboard = original.value("clipboard");
    modes = new QButtonGroup(this);
    const auto choice = [&](const QString &mode, const QString &title, const QString &detail) {
        auto button = new QRadioButton(title);
        button->setObjectName("clipboard." + mode);
        button->setProperty("mode", mode);
        button->setAccessibleDescription(detail);
        modes->addButton(button);
        button->setChecked(mode == clipboard.value("mode").toString());
        board->addRow(button, note(detail));
    };
    choice("focused", "Focused", "Share copies with the desktop receiving keyboard input.");
    choice("shared", "Shared", "Share copies across all connected desktops, including between guests.");
    choice("mac_to_guest", "Local to guest", "Send local copies to all guests. Guest copies stay on their desktop.");
    choice("none", "None", "Keep each clipboard private and block direct paste from this computer.");
    if (!modes->checkedButton()) throw QString("Invalid clipboard mode.");
    limit = new QSpinBox;
    limit->setObjectName("clipboard.max_bytes");
    limit->setRange(1, maxBytes);
    limit->setGroupSeparatorShown(true);
    limit->setValue(clipboard.value("max_bytes").toInt());
    board->addRow("Text limit (bytes)", limit);

    auto integrations = page(tabs, "Integrations");
    const auto connection = original.value("cotal");
    cotal = new QCheckBox("Enable Cotal");
    cotal->setObjectName("cotal.enabled");
    cotal->setChecked(connection.value("enabled").toBool());
    integrations->addRow(cotal);
    integrations->addRow(note("Show agents and their status in the Cotal Mesh sidebar. Saving starts the observer when enabled."));
    executable = field(integrations, "Executable", "cotal.executable", connection.value("executable"));
    space = field(integrations, "Space", "cotal.space", connection.value("space"));
    integrations->addRow(note("Enter the full path to a trusted Cotal executable. Use ~/ for your home folder."));
}

QByteArray Preferences::apply(QByteArray source) const {
    const Settings form{
        {"window", {{"zoom_hotkey", shortcut(zoom->text()).spelling},
                    {"mac_hotkey", shortcut(local->text()).spelling}, {"number_shortcuts", numbers->isChecked()}}},
        {"clipboard", {{"mode", modes->checkedButton()->property("mode")}, {"max_bytes", limit->value()}}},
        {"cotal", {{"enabled", cotal->isChecked()}, {"executable", executable->text()}, {"space", space->text()}}}};
    auto current = readSettings(source);
    for (const auto &[section, fields] : form.asKeyValueRange()) {
        const auto before = original.value(section);
        auto &latest = current[section];
        QVariantMap edits;
        for (const auto &[key, value] : fields.asKeyValueRange()) {
            if (value == before.value(key) || value == latest.value(key)) continue;
            if (latest.value(key) != before.value(key))
                throw QString("%1.%2 changed on disk. Reopen Settings and try again.").arg(section, key);
            edits.insert(key, value);
            latest.insert(key, value);
        }
        if (edits.isEmpty()) continue;
        if (section == "window") validateKeys(latest);
        if (section == "cotal") {
            // Never enable a different executable or space than the user saw.
            if (latest.value("enabled").toBool() && latest != fields)
                throw QString("Cotal settings changed on disk. Reopen Settings to review them.");
            CotalSettings{latest.value("enabled").toBool(), latest.value("executable").toString(),
                          latest.value("space").toString(), {}}.validate();
        }
        source = patchSettings(std::move(source), section, edits);
    }
    return source;
}
