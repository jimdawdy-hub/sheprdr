#include "workspace.h"
#include "sharing.h"
#include "palette.h"
#include <QPointer>
#include <QAction>
#include <QApplication>
#include <QBoxLayout>
#include <QGridLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QListWidget>
#include <QPushButton>
#include <QScrollArea>
#include <QTimer>
#include <QToolButton>
#include <algorithm>

void Workspace::setupViews(QVBoxLayout *layout) {
    auto tools = new QHBoxLayout;
    tools->setSpacing(4);
    layout->insertLayout(0, tools);
    auto button = [&](QString label, QString name, auto action) {
        auto control = new QToolButton;
        control->setText(label);
        control->setObjectName(name);
        control->setFocusPolicy(Qt::NoFocus);
        tools->addWidget(control);
        connect(control, &QToolButton::clicked, this, action);
        return control;
    };
    layout->removeWidget(area);
    auto row = new QHBoxLayout;
    layout->insertLayout(1, row, 1);
    hosts = new QListWidget;
    hosts->setObjectName("hosts");
    hosts->setMaximumWidth(200);
    hosts->setMinimumWidth(125);
    hosts->hide();
    row->addWidget(hosts);
    row->addWidget(area, 1);
    button("Hosts", "sidebar", [this] { hosts->setVisible(hosts->isHidden()); });
    for (auto name : {"Grid", "Hero", "Split"}) {
        auto mode = View(viewButtons.size());
        auto view = button(name, QString(name).toLower(), [this, mode] { setView(mode); });
        view->setCheckable(true);
        viewButtons << view;
    }
    button("Zoom", "zoom", [this] { toggleZoom(); });
    button("Pop Out", "pop", [this] { pop(selected); });
    offline = button("Offline", "offline", [this] { refresh(); });
    offline->setCheckable(true);
    tools->addStretch();
    auto inputs = new QToolButton;
    inputs->setObjectName("inputs");
    inputs->setText("Mic && Camera");
    inputs->setFocusPolicy(Qt::NoFocus);
    inputs->setPopupMode(QToolButton::InstantPopup);
    inputs->setMenu(sharing->options);
    tools->addWidget(inputs);
    button("Find", "commands", [this] { showCommands(); });
    empty = new QLabel("Expand Offline or close a pop-out to return a desktop.");
    empty->setAlignment(Qt::AlignCenter);
    empty->setWordWrap(true);
    row->addWidget(empty, 1);
    strip = new QScrollArea;
    strip->setObjectName("filmstrip");
    strip->setWidgetResizable(true);
    strip->setFixedHeight(135);
    strip->setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    auto rail = new QWidget;
    auto previews = new QHBoxLayout(rail);
    previews->setContentsMargins(0, 0, 0, 0);
    strip->setWidget(rail);
    layout->insertWidget(2, strip);
    if (!tiles.isEmpty()) selected = tiles.first();
    for (auto tile : tiles) {
        tile->setParent(grid->parentWidget());
        tile->setWindowTitle(tile->configuration().label);
        auto pin = new QAction("Pin for Split", tile);
        pin->setObjectName("pin");
        pin->setCheckable(true);
        tile->addAction(pin);
        tile->setContextMenuPolicy(Qt::ActionsContextMenu);
        connect(pin, &QAction::triggered, this, [this, tile](bool pinned) {
            pins.removeAll(tile);
            if (pinned) pins << tile;
            if (pins.size() > 2) pins.takeFirst()->findChild<QAction *>("pin")->setChecked(false);
            refresh();
        });
        auto preview = new QToolButton;
        preview->setObjectName("preview");
        preview->setFixedSize(178, 108);
        preview->setIconSize(QSize(150, 80));
        preview->setToolButtonStyle(Qt::ToolButtonTextUnderIcon);
        preview->setText(fontMetrics().elidedText(tile->configuration().label, Qt::ElideRight, 158));
        previews->addWidget(preview);
        thumbnailsByTile << preview;
        connect(preview, &QToolButton::clicked, this, [this, tile] { select(tile); });
        connect(tile, &Tile::stateChanged, this, &Workspace::refresh, Qt::QueuedConnection);
    }
    previews->addStretch();
    connect(hosts, &QListWidget::itemActivated, this, [this](QListWidgetItem *item) {
        auto tile = tiles.at(item->data(Qt::UserRole).toInt());
        select(tile);
        if (!tile->connecting()) tile->findChild<QPushButton *>("connection")->click();
    });
    connect(hosts, &QListWidget::itemClicked, this, [this](QListWidgetItem *item) {
        select(tiles.at(item->data(Qt::UserRole).toInt()));
    });
    auto timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &Workspace::thumbnails);
    timer->start(250);
    qApp->installEventFilter(this);
}

QList<Tile *> Workspace::ordered() const {
    auto result = tiles;
    auto rank = [](Tile *tile) { return tile->ready() ? 0 : tile->connecting() ? 1 : 2; };
    std::stable_sort(result.begin(), result.end(), [rank](Tile *a, Tile *b) { return rank(a) < rank(b); });
    return result;
}

QList<Tile *> Workspace::visibleTiles() const {
    auto visible = ordered();
    visible.removeIf([this](Tile *tile) {
        return tile->isWindow() || (offline->isChecked() && !tile->connecting());
    });
    if (visible.contains(zoomed)) return {zoomed};
    if (view == View::Grid) return visible;
    auto promote = [&](Tile *tile) {
        if (visible.removeOne(tile)) visible.prepend(tile);
    };
    promote(selected);
    if (view == View::Hero) return visible.mid(0, 1);
    if (pair.contains(selected))
        for (auto it = pair.crbegin(); it != pair.crend(); ++it) promote(*it);
    for (auto it = pins.crbegin(); it != pins.crend(); ++it) promote(*it);
    return visible.mid(0, 2);
}

void Workspace::refresh() {
    auto currentHost = hosts->currentItem() ? hosts->currentItem()->data(Qt::UserRole).toInt() : -1;
    int row = 0;
    int disconnected = 0;
    for (auto tile : ordered()) {
        QString status = tile->ready() ? "Connected" : tile->connecting() ? "Connecting" : "Offline";
        // Keep item identity across selection and status changes. Replacing
        // the item between the two clicks would cancel a double click.
        auto item = row < hosts->count() ? hosts->item(row) : new QListWidgetItem(hosts);
        item->setText(tile->configuration().label + "\n" + status);
        auto index = tiles.indexOf(tile);
        item->setData(Qt::UserRole, index);
        if (index == currentHost) hosts->setCurrentRow(row);
        ++row;
        if (!tile->isWindow() && !tile->connecting()) ++disconnected;
    }
    offline->setText(QString("Offline (%1)").arg(disconnected));
    if (zoomed && (zoomed->isWindow() || (offline->isChecked() && !zoomed->connecting()))) zoomed = nullptr;
    auto current = visibleTiles();
    pair = view == View::Split && !zoomed ? current : QList<Tile *>{};
    if (!current.contains(selected) && (!selected || !selected->isWindow())) selected = current.value(0);
    for (int i = 0; i < viewButtons.size(); ++i)
        viewButtons[i]->setChecked(!zoomed && int(view) == i);
    empty->setVisible(current.isEmpty());
    area->setVisible(!current.isEmpty());
    bool any = false;
    for (int i = 0; i < tiles.size(); ++i) {
        auto tile = tiles[i];
        const bool show = !tile->isWindow() && !current.contains(tile) &&
                          (!offline->isChecked() || tile->connecting());
        thumbnailsByTile[i]->setObjectName(show ? "thumbnail" : "preview");
        thumbnailsByTile[i]->setVisible(show);
        any |= show;
    }
    strip->setVisible(view == View::Hero && !zoomed && any);
    thumbnails();
    columns = 0;
    arrange();
}

void Workspace::thumbnails() {
    if (!strip->isVisible()) return;
    for (int i = 0; i < tiles.size(); ++i) {
        auto preview = thumbnailsByTile[i];
        if (preview->visibleRegion().isEmpty()) continue;
        auto frame = tiles[i]->frame();
        preview->setIcon(frame.isNull() ? QIcon{} :
            QIcon(QPixmap::fromImage(frame.scaled(preview->iconSize(), Qt::KeepAspectRatio))));
    }
}

void Workspace::select(Tile *tile) {
    if (!tile) return;
    if (!tile->connecting()) offline->setChecked(false);
    selected = tile;
    if (tile->isWindow()) {
        tile->raise();
        tile->activateWindow();
    } else {
        if (!window()->isActiveWindow()) {
            // A compositor may decline activation. Release the old guest first.
            if (auto focus = QApplication::focusWidget()) focus->clearFocus();
            window()->raise();
            window()->activateWindow();
        }
        if (zoomed) zoomed = selected;
        if (view == View::Split && pins.size() == 2 && !pins.contains(tile)) zoomed = tile;
        refresh();
        area->ensureWidgetVisible(tile, 0, 0);
    }
    tile->focusDesktop();
}

void Workspace::setView(View next) {
    auto focus = QApplication::focusWidget();
    bool typing = focus && focus->objectName() == "screen";
    view = next;
    zoomed = nullptr;
    pair.clear();
    refresh();
    if (typing && focus->isVisible()) focus->setFocus();
    else setFocus();
}

void Workspace::toggleZoom() {
    if (selected && selected->isWindow()) {
        if (selected->isMaximized()) selected->showNormal();
        else selected->showMaximized();
        return;
    }
    bool typing = selected && selected->findChild<QWidget *>("screen")->hasFocus();
    auto previous = selected;
    zoomed = zoomed ? nullptr : selected;
    refresh();
    if (typing && previous->isVisible()) previous->focusDesktop();
    else setFocus();
}

void Workspace::pop(Tile *tile) {
    if (!tile) return;
    bool typing = tile->findChild<QWidget *>("screen")->hasFocus();
    zoomed = nullptr;
    if (tile->isWindow()) {
        tile->setParent(grid->parentWidget());
        offline->setChecked(false);
        selected = tile;
    } else {
        tile->setParent(this, Qt::Window);
        tile->resize(960, 620);
        tile->show();
    }
    refresh();
    if (typing && tile->isVisible()) tile->focusDesktop();
    else if (tile->isWindow()) tile->setFocus();
    else setFocus();
}

bool Workspace::shortcut(QKeyEvent *event) {
    int key = event->key();
    // An app switch can take the matching release out of this process.
    if (!event->isAutoRepeat()) consumed.remove(key);
    const auto mods = Qt::ControlModifier | Qt::AltModifier;
    if (event->keyCombination() == property("releaseKey").value<QKeyCombination>())
        return false;
    auto zoom = property("zoomKey").isValid() ? property("zoomKey").value<QKeyCombination>()
                                             : QKeyCombination(mods, Qt::Key_Z);
    const auto numbers = property("numberShortcuts");
    bool focus = key >= Qt::Key_1 && key <= Qt::Key_9 && (!numbers.isValid() || numbers.toBool());
    if (event->keyCombination() == zoom) {
        if (!event->isAutoRepeat()) toggleZoom();
    } else if (event->modifiers() == mods && focus) {
        if (!event->isAutoRepeat()) select(ordered().value(key - Qt::Key_1));
    } else if (event->modifiers() == mods) {
        if (event->isAutoRepeat()) return consumed.contains(key);
        switch (key) {
        case Qt::Key_K: showCommands(); break;
        case Qt::Key_G: setView(View::Grid); break;
        case Qt::Key_H: setView(View::Hero); break;
        case Qt::Key_S: setView(View::Split); break;
        case Qt::Key_O: pop(selected); break;
        default: return false;
        }
    } else return false;
    consumed.insert(key);
    return true;
}

void Workspace::showCommands() {
    if (QApplication::activeModalWidget()) return;
    auto owner = selected && selected->isWindow() ? selected->window() : window();
    QPointer<QWidget> original = owner->focusWidget();
    if (original) original->clearFocus();
    QList<PaletteCommand> commands;
    for (auto tile : ordered()) {
        const auto &p = tile->configuration();
        commands << PaletteCommand{p.label, p.app.isEmpty() ? "RDP" : "Sunshine",
                                   [this, tile] { select(tile); }};
    }
    commands << PaletteCommand{"Grid", "Layout", [this] { setView(View::Grid); }}
             << PaletteCommand{"Hero + Filmstrip", "Layout", [this] { setView(View::Hero); }}
             << PaletteCommand{"Split", "Layout", [this] { setView(View::Split); }}
             << PaletteCommand{"Overview / Zoom", "Layout", [this] { toggleZoom(); }}
             << PaletteCommand{"Pop Out / Snap Back", "Window", [this] { pop(selected); }}
             << PaletteCommand{"Show or hide offline desktops", "Hosts", [this] { offline->click(); }};
    auto palette = new Palette(commands, owner);
    palette->setAttribute(Qt::WA_DeleteOnClose);
    connect(palette, &QDialog::rejected, this, [palette, original] {
        if (original && !palette->property("dismissedByFocusLoss").toBool() && original->isVisible())
            original->setFocus();
    });
    palette->open();
}
