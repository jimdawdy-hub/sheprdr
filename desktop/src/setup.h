#pragma once
#include "document.h"
#include <QDialog>
#include <functional>

class QCheckBox;
class QComboBox;
class QFormLayout;
class QLabel;
class QLineEdit;
class QListWidget;
class QPushButton;
class QSpinBox;

class Setup final : public QDialog {
public:
    Setup(const Document &doc, std::function<void(QByteArray)> save, QWidget *parent);
    void refresh(const QString &selected);
private:
    const Document &doc;
    const std::function<void(QByteArray)> save;
    QListWidget *list;
    QPushButton *toggle, *up, *down;
    QFormLayout *form;
    QLineEdit *label, *host, *user, *pin, *app, *ssh, *login;
    QComboBox *kind, *display, *reconnect;
    QCheckBox *usage;
    QLineEdit *directory, *wake;
    QSpinBox *port, *width, *height, *fps;
    QLabel *status;
    QString id;
    void load(int index);
    void moveBy(int offset);
    void saveProfile();
    void visibility();
    void protocol();
    bool eventFilter(QObject *object, QEvent *event) override;
};
