#pragma once
#include "document.h"
#include "workspace.h"
#include <QMainWindow>

class Launcher final : public QMainWindow {
public:
    Launcher(const QString &path, CredentialStore &store);
private:
    void showSetup();
    void editProfile(const QString &id);
    void showPreferences();
    void reload();
    void save(const QByteArray &source);
    Document document;
    CredentialStore &store;
};
