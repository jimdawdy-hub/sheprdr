#pragma once
#include <QApplication>
#include <QFile>
#include <QKeyEvent>
#include <QProcess>
#include <QWidget>

// A disposable guest can drive its virtual keyboard from outside the
// compositor. The nested KDE test instead sends keys to the outer Xvfb.
inline int shortcut(const QStringList &args) {
    if (!QFile::exists("/run/sheprdr-test") || QFile::exists("/dev/uinput")) return -1;
    if (QFile::exists("/run/sheprdr-test-keyboard"))
        return QProcess::execute("/run/sheprdr-test-keyboard", args);
    if (qgetenv("DISPLAY") != ":71") return -1;
    return QProcess::execute("xdotool", args);
}

inline void sendKey(unsigned scan, bool down, bool repeat = false) {
    auto target = QApplication::focusWidget();
    if (!target) return;
    QKeyEvent event(down ? QEvent::KeyPress : QEvent::KeyRelease, Qt::Key_unknown,
                    {}, scan, 0, 0, {}, repeat);
    QApplication::sendEvent(target, &event);
}
