#pragma once
#include <QKeyCombination>
#include <functional>
#include <memory>

class QWindow;

inline constexpr QKeyCombination localKeyboardShortcut{
    Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier, Qt::Key_Z};

struct ShortcutCapture {
    virtual ~ShortcutCapture() = default;
    virtual void select(QWindow *window) = 0; // nullptr restores local shortcuts.
};

std::unique_ptr<ShortcutCapture> createCapture(std::function<void(bool)> activeChanged);
