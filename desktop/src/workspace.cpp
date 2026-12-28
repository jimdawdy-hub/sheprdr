#include "workspace.h"
#include "shortcuts.h"
#include <QVBoxLayout>
#include <QEvent>
#include <QGridLayout>
#include <QScrollArea>
#include <QScrollBar>
#include <QTimer>
#include <QKeySequence>
#include <QLabel>

Workspace::Workspace(const QList<Profile> &workspace, CredentialStore &store) {
    setWindowTitle("Sheprdr");
    setFocusPolicy(Qt::ClickFocus);
    resize(1360, 540);
    auto layout = new QVBoxLayout(this);
    area = new QScrollArea;
    area->setFrameShape(QFrame::NoFrame);
    area->setFocusPolicy(Qt::NoFocus);
    area->setWidgetResizable(true);
    auto content = new QWidget;
    grid = new QGridLayout(content);
    grid->setContentsMargins(0, 0, 0, 0);
    area->setWidget(content);
    layout->addWidget(area, 1);
    auto keyboard = new QLabel("Local keyboard  ·  Click a picture to type");
    keyboard->setTextFormat(Qt::PlainText);
    keyboard->setObjectName("keyboard");
    keyboard->setWordWrap(true);
    if (!workspace.isEmpty())
        keyboard->setToolTip(QKeySequence(workspace.first().releaseKey).toString() + " to release");
    layout->addWidget(keyboard);
    for (const auto &profile : workspace) {
        auto tile = new Tile(profile, store);
        tile->setMinimumHeight(260);
        tiles.append(tile);
        connect(tile, &Tile::routingChanged, keyboard, [keyboard](bool selected, bool shortcuts) {
            if (!selected) {
                keyboard->setText("Local keyboard  ·  Click a picture to type");
                return;
            }
            const QString status = shortcuts ? "Shortcuts remote" : "Shortcuts local";
            keyboard->setText("Remote keyboard  ·  " + status + "  ·  " + keyboard->toolTip());
        });
    }
    auto releaseOutside = [this] {
        if (resizing) return;
        auto screen = focusWidget();
        if (screen && screen->hasFocus() && screen->objectName() == "screen" &&
            !area->viewport()->rect().intersects(QRect(screen->mapTo(area->viewport(), QPoint()), screen->size())))
            setFocus();
    };
    connect(area->verticalScrollBar(), &QScrollBar::valueChanged, this, releaseOutside);
    connect(area->horizontalScrollBar(), &QScrollBar::valueChanged, this, releaseOutside);
    area->viewport()->installEventFilter(this);
    arrange();
    setStyleSheet(R"(
        QWidget { background: #171d26; color: #e5ebf3; font-size: 14px; }
        QLabel#title { font-size: 17px; font-weight: 600; }
        QLabel#state { color: #a4b6ca; padding: 0 8px; }
        QLabel#keyboard { color: #b0c7dc; padding: 2px 9px 6px; }
        QWidget#notice, QLabel#message { background: #0e141d; }
        QPushButton, QLineEdit { background: #293548; border: 1px solid #46566e;
                     padding: 8px 14px; border-radius: 6px; }
        QPushButton:hover { background: #384860; }
        QPushButton:focus, QLineEdit:focus { border-color: #50d9be; }
        QPushButton#accept { background: #50d9be; color: #102328; }
        QPushButton:disabled { color: #9aa9bd; }
    )");
}

bool Workspace::eventFilter(QObject *watched, QEvent *event) {
    if (watched == area->viewport() && event->type() == QEvent::Resize) {
        if (!resizing) {
            resizing = true;
            QTimer::singleShot(0, this, [this] {
                resizing = false;
                auto screen = focusWidget();
                if (!screen || !screen->hasFocus() || screen->objectName() != "screen") return;
                area->ensureWidgetVisible(screen, 0, 0);
                if (screen->visibleRegion().isEmpty()) setFocus();
            });
        }
        arrange();
    }
    return QWidget::eventFilter(watched, event);
}

void Workspace::arrange() {
    const int count = int(tiles.size());
    const int across = qBound(1, area->viewport()->width() / 500, qMax(1, count));
    if (columns == across) return;
    // Keep the widgets and their live connections in place while reflowing.
    while (grid->count()) delete grid->takeAt(0);
    for (int i = 0; i < grid->columnCount(); ++i) grid->setColumnStretch(i, 0);
    for (int i = 0; i < grid->rowCount(); ++i) grid->setRowStretch(i, 0);
    columns = across;
    for (int i = 0; i < count; ++i) {
        grid->addWidget(tiles[i], i / columns, i % columns);
        grid->setColumnStretch(i % columns, 1);
        grid->setRowStretch(i / columns, 1);
    }
}
