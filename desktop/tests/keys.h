#pragma once
#include <QApplication>
#include <QKeyEvent>
#include <QWidget>

inline void sendKey(unsigned scan, bool down, bool repeat = false) {
    auto target = QApplication::focusWidget();
    if (!target) return;
    QKeyEvent event(down ? QEvent::KeyPress : QEvent::KeyRelease, Qt::Key_unknown,
                    {}, scan, 0, 0, {}, repeat);
    QApplication::sendEvent(target, &event);
}
