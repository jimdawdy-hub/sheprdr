#pragma once
#include "tile.h"

class QGridLayout;
class QScrollArea;

class Workspace final : public QWidget {
public:
    Workspace(const QList<Profile> &workspace, CredentialStore &store);
private:
    bool eventFilter(QObject *watched, QEvent *event) override;
    void arrange();
    QScrollArea *area;
    QGridLayout *grid;
    QList<Tile *> tiles;
    int columns = 0;
    bool resizing = false;
};
