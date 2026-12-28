#pragma once
#include "document.h"
#include <QDialog>
#include <functional>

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
private:
    const Document &doc;
    const std::function<void(QByteArray)> save;
    QListWidget *list;
    QPushButton *toggle, *up, *down;
    QFormLayout *form;
    QLineEdit *label, *host, *user, *pin, *app, *ssh, *login;
    QComboBox *kind, *display;
    QSpinBox *port, *width, *height, *fps;
    QLabel *status;
    QString id;
    void refresh(const QString &selected);
    void load(int index);
    void moveBy(int offset);
    void saveProfile();
    void visibility();
    void protocol();
};
