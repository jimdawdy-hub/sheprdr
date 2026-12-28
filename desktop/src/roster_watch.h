#pragma once
#include "document.h"
#include "roster_stream.h"
#include <QTimer>
#include <sys/types.h>

class QSocketNotifier;

class RosterWatch final : public QObject {
    Q_OBJECT
public:
    explicit RosterWatch(const CotalSettings &settings);
    ~RosterWatch() override;
    void restart();
    const RosterStream &roster() const { return stream; }
signals:
    void changed();

private:
    void start();
    void stop();
    void readOutput();
    void exited();
    void unavailable(const QString &reason);

    const CotalSettings settings;
    RosterStream stream;
    pid_t child = -1;
    QSocketNotifier *output = nullptr;
    QSocketNotifier *exitEvent = nullptr;
    QTimer retry, eof;
    int delay = 1;
};
