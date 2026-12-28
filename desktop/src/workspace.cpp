#include "broadcast.h"
#include "workspace.h"
#include "shortcuts.h"
#include <QHBoxLayout>
#include <QKeySequence>
#include <QLabel>

Workspace::Workspace(const QList<Profile> &workspace, CredentialStore &store) {
    setWindowTitle("Sheprdr");
    setFocusPolicy(Qt::ClickFocus);
    resize(1360, 540);
    auto layout = new QVBoxLayout(this);
    auto row = new QHBoxLayout;
    layout->addLayout(row, 1);
    auto keyboard = new QLabel("Local keyboard  ·  Click a picture to type");
    keyboard->setTextFormat(Qt::PlainText);
    keyboard->setObjectName("keyboard");
    layout->addWidget(new Broadcast(this));
    keyboard->setWordWrap(true);
    layout->addWidget(keyboard);
    bool haveRdp = false, haveStream = false;
    for (const auto &profile : workspace) {
        bool &shown = profile.app.isEmpty() ? haveRdp : haveStream;
        if (shown) continue;
        shown = true;
        auto tile = new Tile(profile, store);
        row->addWidget(tile, 1);
        connect(tile, &Tile::routingChanged, keyboard, [keyboard](bool selected, bool shortcuts) {
            if (!selected) {
                keyboard->setText("Local keyboard  ·  Click a picture to type");
                return;
            }
            const QString status = shortcuts ? "Shortcuts remote" : "Shortcuts local";
            keyboard->setText("Remote keyboard  ·  " + status + "  ·  " +
                              QKeySequence(localKeyboardShortcut).toString() + " to release");
        });
    }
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
