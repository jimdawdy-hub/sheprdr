#include "clipboard.h"
#include "session.h"
#include <QMimeData>
#include <QPushButton>

Clipboard::Clipboard(const Profile &p, Session &s, QPushButton &b)
    : profile(p), session(s), button(b) {}

bool Clipboard::automatic() const {
    return profile.clipboardMode == "shared" || profile.clipboardMode == "mac_to_guest" ||
           (profile.clipboardMode == "focused" && selected);
}

bool Clipboard::receives() const {
    return automatic() && profile.clipboardMode != "mac_to_guest";
}

void Clipboard::status(const QString &text, bool enabled) {
    button.setText(text);
    button.setEnabled(enabled);
}

bool Clipboard::allowed(const QMimeData *mime, bool explicitCopy) {
    if (!mime || mime->hasUrls()) return false;
    if (explicitCopy) return true;
    for (const auto &format : mime->formats()) {
        auto type = format.toLower();
        if (type.contains("passwordmanagerhint") || type.contains("keepassxc") ||
            type == "application/x-secret" || type == "org.nspasteboard.concealedtype" ||
            type == "org.nspasteboard.transienttype") return false;
    }
    return true;
}

QString Clipboard::plain(const QMimeData *mime) const {
    if (!mime->hasText()) return {};
    auto value = mime->text();
    if (value.size() > profile.maxBytes || value.contains(QChar::Null) ||
        !value.isValidUtf16() || value.toUtf8().size() > profile.maxBytes) return {};
    return value;
}
