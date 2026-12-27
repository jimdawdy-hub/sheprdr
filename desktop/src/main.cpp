#include "workspace.h"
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
        QFile file(app.arguments().value(1, "config.toml"));
        if (!file.open(QIODevice::ReadOnly) || file.size() > 1024 * 1024)
            throw QString("Cannot open the workspace. Pass a config.toml file up to 1 MiB.");
        auto workspace = profiles(file.readAll());
        Workspace window(workspace, *store);
        window.show();
        return app.exec();
    } catch (const QString &error) {
        QMessageBox::warning(nullptr, "Sheprdr", error);
        return 1;
    }
}
