#include "launcher.h"
#include <QStandardPaths>
#include <QApplication>
#include <QFile>
#include <QIcon>
#include <QMessageBox>

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setApplicationName("Sheprdr");
    app.setDesktopFileName("sheprdr");
    app.setWindowIcon(QIcon(":/sheprdr-256.png"));
    auto store = systemCredentials();
    try {
        auto path = app.arguments().value(1);
        if (path.isEmpty()) {
            path = QFile::exists("config.toml") ? "config.toml" :
                QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + "/sheprdr/config.toml";
        }
        Launcher window(path, *store);
        window.show();
        return app.exec();
    } catch (const QString &error) {
        QMessageBox::warning(nullptr, "Sheprdr", error);
        return 1;
    }
}
