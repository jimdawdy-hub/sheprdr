#include "workspace.h"
#include <QHBoxLayout>

Workspace::Workspace(const QList<Profile> &workspace, CredentialStore &store) {
    setWindowTitle("Sheprdr");
    setFocusPolicy(Qt::ClickFocus);
    resize(1360, 540);
    auto layout = new QHBoxLayout(this);
    bool haveRdp = false, haveStream = false;
    for (const auto &profile : workspace) {
        bool &shown = profile.app.isEmpty() ? haveRdp : haveStream;
        if (shown) continue;
        shown = true;
        layout->addWidget(new Tile(profile, store), 1);
    }
    setStyleSheet(R"(
        QWidget { background: #171d26; color: #e5ebf3; font-size: 14px; }
        QLabel#title { font-size: 17px; font-weight: 600; }
        QLabel#state { color: #a4b6ca; padding: 0 8px; }
        QWidget#notice, QLabel#message { background: #0e141d; }
        QPushButton, QLineEdit { background: #293548; border: 1px solid #46566e;
                     padding: 8px 14px; border-radius: 6px; }
        QPushButton:hover { background: #384860; }
        QPushButton:focus, QLineEdit:focus { border-color: #50d9be; }
        QPushButton#accept { background: #50d9be; color: #102328; }
        QPushButton:disabled { color: #9aa9bd; }
    )");
}
