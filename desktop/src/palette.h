#pragma once

#include <QDialog>
#include <QList>
#include <QString>
#include <functional>

class QLabel;
class QLineEdit;
class QTreeWidget;

struct PaletteCommand {
    QString title, detail;
    std::function<void()> action;
};

class Palette final : public QDialog {
    Q_OBJECT
public:
    Palette(QList<PaletteCommand> commands, QWidget *parent);
    void accept() override;
    void done(int result) override;

private:
    void showEvent(QShowEvent *event) override;
    bool event(QEvent *event) override;
    bool eventFilter(QObject *watched, QEvent *event) override;
    void updateMatches();
    void selectRow(int row);

    const QList<PaletteCommand> commands;
    QLineEdit *search;
    QTreeWidget *results;
    QLabel *empty;
    bool composing = false;
    bool closing = false;
};
