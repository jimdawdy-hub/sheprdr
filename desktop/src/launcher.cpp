#include "launcher.h"
#include "setup.h"
#include "preferences.h"
#include <QDialogButtonBox>
#include <QLabel>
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
    reload();
    if (document.visible().isEmpty()) showSetup();
}

void Launcher::reload() {
    if (!document.shortcutWarning.isEmpty()) statusBar()->showMessage(document.shortcutWarning);
    else if (auto bar = findChild<QStatusBar *>()) bar->clearMessage();
    auto visible = document.visible();
    if (visible.isEmpty()) {
        auto empty = new QLabel("Use Setup to add or restore a desktop.");
        empty->setAlignment(Qt::AlignCenter);
        setCentralWidget(empty);
    } else {
        setCentralWidget(new Workspace(visible, store));
    }
    for (auto tile : centralWidget()->findChildren<Tile *>())
        connect(tile, &Tile::editProfile, this, &Launcher::editProfile);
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
    setup->open();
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
