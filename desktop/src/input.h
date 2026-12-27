#pragma once
#include <QPoint>

int physicalKey(unsigned nativeCode);

int keyboardLocks(unsigned nativeModifiers);

struct Input {
    enum Kind { Key, Move, Button, Wheel } kind;
    int code = 0;
    bool down = false;
    bool repeat = false;
    QPoint position{};
    QPoint scroll{};
    int locks = -1;
};
