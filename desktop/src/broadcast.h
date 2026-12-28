#pragma once
#include <QPointer>
#include <QPushButton>
#include <QSet>
#include <QTimer>

class Tile;
struct Input;

class Broadcast final : public QPushButton {
    Q_OBJECT
public:
    explicit Broadcast(QWidget *workspace);
    ~Broadcast() override { stop(); }
    void key(const Input &event);
    void paste(bool terminal);
    void stop();

private:
    void choose();
    void start(const QList<QPointer<Tile>> &selection);
    bool available(Tile *tile) const;
    bool current() const;
    bool eventFilter(QObject *object, QEvent *event) override;
    Q_SLOT void prepareForSleep(bool sleeping) { if (sleeping) stop(); }

    QList<QPointer<Tile>> recipients, desktops;
    QSet<int> held;
    QTimer monitor;
};
