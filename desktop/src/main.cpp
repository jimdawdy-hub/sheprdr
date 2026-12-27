#include "tile.h"
#include <QApplication>
#include <QFile>
#include <QHBoxLayout>
#include <QMessageBox>

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setApplicationName("Sheprdr");
    auto store = systemCredentials();
    try {
        QFile file(app.arguments().value(1, "config.toml"));
        if (!file.open(QIODevice::ReadOnly) || file.size() > 1024 * 1024)
            throw QString("Cannot open the workspace. Pass a config.toml file up to 1 MiB.");
        auto workspace = profiles(file.readAll());
        QWidget window;
        window.setWindowTitle("Sheprdr");
        window.resize(960, 640);
        auto layout = new QHBoxLayout(&window);
        layout->addWidget(new Tile(workspace.first(), *store));
        window.setStyleSheet(R"(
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
        window.show();
        return app.exec();
    } catch (const QString &error) {
        QMessageBox::warning(nullptr, "Sheprdr", error);
        return 1;
    }
}
