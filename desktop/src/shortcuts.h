#pragma once
#include <functional>
#include <memory>

class QWindow;

struct ShortcutCapture {
    virtual ~ShortcutCapture() = default;
    virtual void select(QWindow *window) = 0; // nullptr restores local shortcuts.
};

std::unique_ptr<ShortcutCapture> createCapture(std::function<void(bool)> activeChanged);
