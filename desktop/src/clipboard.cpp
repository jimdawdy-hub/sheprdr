#include "clipboard.h"
#include "session.h"
#include <QMimeData>
#include <QApplication>
#include <QClipboard>
#include <QPushButton>
#include <QUrl>

Clipboard::Clipboard(const Profile &p, Session &s, QPushButton &b)
    : profile(p), session(s), button(b) {}

// Wayland may announce the same offer again when focus returns. A new
// offer has its own MIME object, even for identical text. X11 can reuse
// one object for unrelated external selections, so only track our own there.
bool Clipboard::repeatedSelection() {
    auto board = QApplication::clipboard();
    bool track = board->ownsClipboard() || QGuiApplication::platformName() == "wayland";
    auto current = track ? board->mimeData() : nullptr;
    bool repeat = current && current == lastSelection;
    lastSelection = current;
    return repeat;
}

bool Clipboard::automatic() const {
    if (paused) return false;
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

bool Clipboard::allowed(const QMimeData *mime, bool explicitCopy, bool webImage) {
    if (!mime) return false;
    const auto formats = mime->formats();
    if (formats.isEmpty()) return false;
    if (!explicitCopy) {
        for (const auto &format : formats) {
            auto type = format.toLower();
            if (type.contains("passwordmanagerhint") || type.contains("keepassxc") ||
                type == "application/x-secret" || type == "org.nspasteboard.concealedtype" ||
                type == "org.nspasteboard.transienttype") return false;
        }
    }
    if (!formats.contains("text/uri-list")) return true;
    // Qt may expose a browser's picture source as a URL list. Only RDP
    // can take the image bytes. Never send a file selection or its URLs.
    if (!webImage || !formats.contains("image/png")) return false;
    const auto urls = mime->urls();
    if (urls.size() != 1) return false;
    const auto &source = urls.first();
    if (!source.isValid()) return false;
    const auto scheme = source.scheme();
    if (scheme == "data" || scheme == "blob") return true;
    return (scheme == "https" || scheme == "http") && !source.host().isEmpty();
}

QString Clipboard::plain(const QMimeData *mime) const {
    if (!mime->hasText()) return {};
    auto value = mime->text();
    if (value.size() > profile.maxBytes || value.contains(QChar::Null) ||
        !value.isValidUtf16() || value.toUtf8().size() > profile.maxBytes) return {};
    return value;
}
