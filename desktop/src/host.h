#pragma once
#include "profile.h"
#include <QToolButton>
#include <QUrl>
#include <memory>

class HostTools final : public QToolButton {
public:
    HostTools(const Profile &profile, QWidget *tile, QWidget *screen,
              QString ssh = "/usr/bin/ssh", QString sftp = "/usr/bin/sftp");
    ~HostTools() override;
    static QByteArray wakePacket(QString address);
    static QString usage(const QByteArray &report);
    void upload(const QList<QUrl> &urls);
    void sample();
    bool eventFilter(QObject *object, QEvent *event) override;

private:
    struct State;
    std::unique_ptr<State> state;
};
