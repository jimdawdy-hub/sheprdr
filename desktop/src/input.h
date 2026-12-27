#pragma once
#include <QPoint>

int physicalKey(unsigned nativeCode);

struct Input {
    enum Kind { Key, Move, Button, Wheel } kind;
    int code = 0;
    bool down = false;
    bool repeat = false;
    int modifiers = 0;
    QPoint position{};
    QPoint scroll{};
};
