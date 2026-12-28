#include "launcher.h"
#include "setup.h"
#include "preferences.h"
#include "roster.h"
#include "settings_io.h"
#include <QDialogButtonBox>
#include <QInputDialog>
#include <QLabel>
#include <QMenu>
#include <QMenuBar>
#include <QMessageBox>
#include <QPushButton>
#include <QStatusBar>
#include <QVBoxLayout>

Launcher::Launcher(const QString &path, CredentialStore &credentials)
    : document(path), store(credentials) {
    setWindowTitle("Sheprdr");
    resize(1360, 610);
    auto setup = menuBar()->addAction("Setup", this, &Launcher::showSetup);
    setup->setObjectName("showSetup");
    auto settings = menuBar()->addAction("Settings", this, &Launcher::showPreferences);
    settings->setObjectName("showPreferences");
    workspaces = menuBar()->addMenu("Workspaces");
    workspaces->setObjectName("workspaces");
    deletions = new QMenu("Delete Workspace", workspaces);
    deletions->setObjectName("deleteWorkspace");
    refreshWorkspaces();
    reload();
    if (document.visible().isEmpty()) showSetup();
}

void Launcher::refreshWorkspaces() {
    workspaces->clear();
    deletions->clear();
    workspaces->addAction("Save Current Workspace…", this, &Launcher::saveWorkspace)
        ->setObjectName("saveWorkspace");
    workspaces->addAction("All Hosts", this, [this] { openWorkspace({}); })->setObjectName("allHosts");
    if (document.workspaces.isEmpty()) return;
    workspaces->addSection("Saved Workspaces");
    for (const auto &name : document.workspaces.keys()) {
        auto label = QString(name).replace('&', "&&");
        workspaces->addAction(label, this, [this, name] { openWorkspace(name); })->setData(name);
        deletions->addAction(label, this, [this, name] { deleteWorkspace(name); })->setData(name);
    }
    workspaces->addSeparator();
    workspaces->addMenu(deletions);
}

void Launcher::openWorkspace(const QString &name) {
    try {
        save(document.arrangement(name));
    } catch (const QString &why) { statusBar()->showMessage(why); }
}

void Launcher::saveWorkspace() {
    const auto ids = document.visibleIds();
    auto input = new QInputDialog(this);
    input->setAttribute(Qt::WA_DeleteOnClose);
    input->setWindowTitle("Save Current Workspace");
    input->setLabelText("Save the visible desktops in their current order.\n"
                        "Enter an existing name to replace it.\n\nWorkspace name");
    input->setOkButtonText("Save");
    connect(input, &QInputDialog::textValueSelected, this, [this, ids](const QString &name) {
        updateWorkspace(name.trimmed(), ids);
    });
    input->open();
}

void Launcher::deleteWorkspace(const QString &name) {
    auto question = new QMessageBox(QMessageBox::Question, "Delete Workspace", {},
                                    QMessageBox::Yes | QMessageBox::Cancel, this);
    question->setAttribute(Qt::WA_DeleteOnClose);
    question->setTextFormat(Qt::PlainText);
    question->setText(QString("Delete the saved workspace “%1”?").arg(name));
    question->setInformativeText("Your desktops and current connections will stay in place.");
    question->button(QMessageBox::Yes)->setText("Delete");
    question->setDefaultButton(QMessageBox::Cancel);
    connect(question, &QMessageBox::finished, this, [this, name](int result) {
        if (result == QMessageBox::Yes) updateWorkspace(name, {});
    });
    question->open();
}

void Launcher::updateWorkspace(const QString &name, const QVariant &members) {
    try {
        auto source = patchSettings(document.source, "workspaces", {{name, members}});
        // Editing the list of named groups leaves the live desktops alone.
        document.save(source);
        refreshWorkspaces();
        statusBar()->showMessage(members.isValid() ? "Workspace saved." : "Workspace deleted.", 3000);
    } catch (const QString &why) { statusBar()->showMessage(why); }
}

void Launcher::reload() {
    if (!document.shortcutWarning.isEmpty()) statusBar()->showMessage(document.shortcutWarning);
    else if (auto bar = findChild<QStatusBar *>()) bar->clearMessage();
    delete roster;
    roster = nullptr;
    if (document.cotal.enabled) {
        roster = new Roster(document);
        connect(roster, &Roster::focusRequested, this, &Launcher::focusDesktop);
        connect(roster, &Roster::assignmentRequested, this, [this](const QString &agent, const QString &id) {
            try {
                QVariant value = id.isEmpty() ? QVariant{} : QVariant(id);
                document.save(patchSettings(document.source, "cotal.agent_tiles", {{agent, value}}));
                roster->renderRows();
                statusBar()->showMessage(id.isEmpty() ? "Assignment removed." : "Agent assigned.", 3000);
            } catch (const QString &why) { statusBar()->showMessage(why); }
        });
        addDockWidget(Qt::LeftDockWidgetArea, roster);
    }
    auto visible = document.visible();
    if (visible.isEmpty()) {
        auto empty = new QLabel("Use Setup to add or restore a desktop.");
        empty->setAlignment(Qt::AlignCenter);
        setCentralWidget(empty);
    } else {
        auto view = new Workspace(visible, store);
        view->setProperty("zoomKey", QVariant::fromValue(parseShortcut(document.zoom)));
        view->setProperty("releaseKey", QVariant::fromValue(parseShortcut(document.release)));
        view->setProperty("numberShortcuts", document.numbers);
        setCentralWidget(view);
    }
    for (auto tile : centralWidget()->findChildren<Tile *>())
        connect(tile, &Tile::editProfile, this, &Launcher::editProfile);
}

void Launcher::focusDesktop(const QString &id) {
    for (auto tile : centralWidget()->findChildren<Tile *>()) {
        if (tile->profileId() != id || !tile->isVisible() || !tile->isEnabled()) continue;
        auto screen = tile->findChild<QWidget *>("screen");
        // An offline or view-only tile can be selected without connecting
        // it or putting the keyboard on a session button.
        if (screen && screen->isVisible() && screen->isEnabled()) screen->setFocus();
        else tile->setFocus();
        return;
    }
    statusBar()->showMessage("This desktop is outside the current view.", 3000);
}

void Launcher::save(const QByteArray &source) {
    if (source == document.source) return;
    for (auto button : centralWidget()->findChildren<QPushButton *>("connection")) {
        if (button->text() != "Disconnect") continue;
        if (QMessageBox::question(this, "Apply workspace changes",
            "Saving these settings closes the current connections. Save and disconnect?",
            QMessageBox::Save | QMessageBox::Cancel, QMessageBox::Cancel) != QMessageBox::Save)
            throw QString("Changes have not been saved.");
        break;
    }
    document.save(source);
    reload();
}

void Launcher::showSetup() { editProfile({}); }

void Launcher::editProfile(const QString &id) {
    auto setup = new Setup(document, [this](const QByteArray &bytes) { save(bytes); }, this);
    if (!id.isEmpty()) setup->refresh(id);
    setup->setAttribute(Qt::WA_DeleteOnClose);
    // On Wayland a dialog mapped before its parent can end up behind it.
    if (isVisible()) setup->open();
    else QMetaObject::invokeMethod(setup, &QDialog::open, Qt::QueuedConnection);
}

void Launcher::showPreferences() {
    auto dialog = new QDialog(this);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setObjectName("settings");
    dialog->setWindowTitle("Settings");
    auto layout = new QVBoxLayout(dialog);
    try {
        auto preferences = new Preferences(document.source, dialog);
        layout->addWidget(preferences);
        auto error = new QLabel;
        error->setTextFormat(Qt::PlainText);
        error->setWordWrap(true);
        layout->addWidget(error);
        auto buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel);
        buttons->button(QDialogButtonBox::Save)->setObjectName("savePreferences");
        layout->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        connect(buttons, &QDialogButtonBox::accepted, dialog, [=, this] {
            try {
                save(preferences->apply(document.source));
                dialog->accept();
            } catch (const QString &why) { error->setText(why); }
        });
        dialog->open();
    } catch (const QString &why) {
        delete dialog;
        QMessageBox::warning(this, "Settings", why);
    }
}
