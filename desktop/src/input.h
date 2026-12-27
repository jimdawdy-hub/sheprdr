#pragma once
#include <QPoint>
#include <QByteArray>

int physicalKey(unsigned nativeCode);

int keyboardLocks(unsigned nativeModifiers);

struct Input {
    enum Kind { Key, Move, Button, Wheel, Text } kind;
    int code = 0;
    bool down = false;
    bool repeat = false;
    QPoint position{};
    QPoint scroll{};
    int locks = -1;
    QByteArray text{};
};
