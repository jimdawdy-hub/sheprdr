#pragma once
#include "roster_watch.h"
#include <QDockWidget>

class QLabel;
class QListWidget;
class QPushButton;

class Roster final : public QDockWidget {
    Q_OBJECT
public:
    explicit Roster(const Document &document);
    void renderRows();
signals:
    void focusRequested(const QString &tileId);
    void assignmentRequested(const QString &agent, const QString &tileId);
private:
    RosterStream::Agent selected() const;
    void refresh();
    void assignAgent(const QPoint &position);

    const Document &document;
    RosterWatch watch;
    QList<RosterStream::Agent> displayed;
    QPushButton *health, *assign;
    QLabel *details;
    QListWidget *list;
};
