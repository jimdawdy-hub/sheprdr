#pragma once

#include "session.h"
#include <QPointer>
#include <QTimer>
#include <QWidget>
#include <functional>
#include <thread>

class QDialog;
class QLabel;
class QMenu;
class QToolButton;
class Tile;

class MediaSharing final : public QWidget {
    Q_OBJECT
public:
    explicit MediaSharing(QWidget *parent);
    ~MediaSharing() override;
    QMenu *options;
    InputChannels channels() const;
    QToolButton *button(Tile *tile, SheprdrMediaKind kind);
    void leave(Session *session);
    void stopAll();

signals:
    void changed();

private:
    friend class SharingTest;
    struct Route {
        Session *owner = nullptr;
        MediaSession link;
        QString destination, device, state;
        uint64_t grant = 0, capture = 0;
        std::jthread source;
    };
    void choose(Tile *tile, SheprdrMediaKind kind);
    void share(Session *owner, MediaSession link, SheprdrMediaKind kind,
               const QString &destination, const QString &device, SheprdrCameraFormat format);
    void refresh();
    void capture(SheprdrMediaKind kind, SheprdrMediaStatus status);
    void stop(SheprdrMediaKind kind);
    void showStatus(const QString &problem = {});

    std::shared_ptr<SheprdrMedia> controller{sheprdr_media_create(), sheprdr_media_destroy};
    std::function<bool()> canShare;
    QAction *enabled[2];
    Route routes[2];
    QTimer timer;
    QLabel *status;
    QPointer<QDialog> prompt;
    Session *asking = nullptr;
    SheprdrMediaKind pending{};
    std::jthread lookup;
};
