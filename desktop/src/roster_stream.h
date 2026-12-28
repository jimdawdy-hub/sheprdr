#pragma once
#include <QByteArray>
#include <QDateTime>
#include <QList>
#include <optional>
#include <utility>

class RosterStream {
public:
    struct Agent {
        QString id, name, status, activity;
        bool operator==(const Agent &) const = default;
    };

    explicit RosterStream(QString space) : space(std::move(space)) {}
    void append(QByteArrayView bytes);
    void disconnected(const QString &reason);
    bool current() const { return updated.isValid() && issue.isEmpty(); }
    QString health() const;
    QString explanation() const;

    QList<Agent> agents;
    QDateTime updated;

private:
    void record();
    QString space, issue;
    std::optional<bool> connected;
    bool warning = false, discarding = false;
    QByteArray pending;
};
