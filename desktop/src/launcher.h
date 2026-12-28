#pragma once
#include "document.h"
#include "workspace.h"
#include <QMainWindow>

class Roster;

class Launcher final : public QMainWindow {
public:
    Launcher(const QString &path, CredentialStore &store);
private:
    void showSetup();
    void editProfile(const QString &id);
    void showPreferences();
    void refreshWorkspaces();
    void openWorkspace(const QString &name);
    void saveWorkspace();
    void deleteWorkspace(const QString &name);
    void updateWorkspace(const QString &name, const QVariant &members);
    void reload();
    void focusDesktop(const QString &id);
    void save(const QByteArray &source);
    Document document;
    CredentialStore &store;
    QMenu *workspaces;
    QMenu *deletions;
    Roster *roster = nullptr;
};
