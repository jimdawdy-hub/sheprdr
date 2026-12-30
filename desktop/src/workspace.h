#pragma once
#include "tile.h"

class QGridLayout;
class QVBoxLayout;
class QListWidget;
class QToolButton;
class QLabel;
class QScrollArea;

class Workspace final : public QWidget {
public:
    Workspace(const QList<Profile> &workspace, CredentialStore &store);
private:
    bool eventFilter(QObject *watched, QEvent *event) override;
    enum class View { Grid, Hero, Split };
    void setupViews(QVBoxLayout *layout);
    void arrange();
    void refresh();
    void select(Tile *tile);
    void setView(View next);
    void toggleZoom();
    void pop(Tile *tile);
    void showCommands();
    void thumbnails();
    QList<Tile *> ordered() const;
    QList<Tile *> visibleTiles() const;
    bool shortcut(QKeyEvent *event);
    Tile *selected = nullptr;
    MediaSharing *sharing;
    Tile *zoomed = nullptr;
    View view = View::Grid;
    QList<Tile *> pins, pair;
    QListWidget *hosts;
    QScrollArea *strip;
    QToolButton *offline;
    QLabel *empty;
    QList<QToolButton *> thumbnailsByTile;
    QList<QToolButton *> viewButtons;
    QSet<int> consumed;
    QScrollArea *area;
    QGridLayout *grid;
    QList<Tile *> tiles;
    int columns = 0;
    bool resizing = false;
};
