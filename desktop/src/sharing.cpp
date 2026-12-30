#include "sharing.h"
#include "linux/capture.h"
#include "linux/media_privacy.h"
#include "tile.h"
#include <sheprdr_rdp.h>
#include <QApplication>
#include <QBoxLayout>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QMenu>
#include <QPushButton>
#include <QStyle>
#include <QToolButton>

namespace {
constexpr auto kinds = {SHEPRDR_MICROPHONE, SHEPRDR_CAMERA};
const QString names[] = {"Microphone", "Camera"};
constexpr SheprdrCameraFormat presets[] = {{640, 360, 15}, {1280, 720, 30}, {1920, 1080, 30}};

QString stateText(SheprdrMediaKind kind, const SheprdrMediaStatus &status) {
    if (status.capture) return status.video_sent ? "Sending" : "Capturing";
    if (kind == SHEPRDR_CAMERA && !status.announced) return "Waiting for desktop";
    return "Ready";
}
}

MediaSharing::MediaSharing(QWidget *parent) : QWidget(parent), options(new QMenu(this)) {
    auto privacy = new MediaPrivacy(this);
    canShare = [privacy] { return privacy->canShare(); };
    connect(privacy, &MediaPrivacy::interrupted, this, &MediaSharing::stopAll);
    connect(qApp, &QApplication::aboutToQuit, this, &MediaSharing::stopAll);
    connect(&timer, &QTimer::timeout, this, &MediaSharing::refresh);
    for (auto kind : kinds) {
        auto item = options->addAction("Enable " + names[kind].toLower() + " on new RDP connections");
        item->setObjectName("enable" + names[kind]);
        item->setCheckable(true);
        enabled[kind] = item;
        connect(item, &QAction::toggled, this, [this, kind](bool allow) {
            if (!allow) {
                if (prompt && pending == kind) prompt->reject();
                stop(kind);
            }
            showStatus();
        });
    }
    options->addSeparator();
    options->addAction("Stop All Media Sharing", this, &MediaSharing::stopAll);
    auto row = new QHBoxLayout(this);
    row->setContentsMargins(4, 0, 4, 0);
    status = new QLabel;
    status->setTextFormat(Qt::PlainText);
    status->setWordWrap(true);
    row->addWidget(status, 1);
    auto all = new QPushButton("Stop All");
    all->setObjectName("stopMedia");
    all->setStyleSheet("background: #b8303a; color: white;");
    connect(all, &QPushButton::clicked, this, &MediaSharing::stopAll);
    row->addWidget(all);
    hide();
}

MediaSharing::~MediaSharing() {
    stopAll();
}

InputChannels MediaSharing::channels() const {
    return {controller, enabled[SHEPRDR_MICROPHONE]->isChecked(), enabled[SHEPRDR_CAMERA]->isChecked()};
}

QToolButton *MediaSharing::button(Tile *tile, SheprdrMediaKind kind) {
    auto control = new QToolButton(tile);
    control->setObjectName(names[kind].toLower());
    control->setStyleSheet("QToolButton[sharing=true] { background: #b8303a; color: white; }");
    auto update = [this, tile, kind, control] {
        const auto &route = routes[kind];
        const bool active = route.owner && route.owner == tile->session;
        control->setVisible(enabled[kind]->isChecked());
        control->setEnabled(tile->ready() && tile->session && !tile->viewOnly->isChecked());
        const QString label = kind == SHEPRDR_MICROPHONE ? "Mic" : "Camera";
        control->setText(label + " · " + (active ? route.state : "Off"));
        control->setAccessibleName((active ? "Stop " : "Share ") + names[kind]);
        control->setToolTip(control->accessibleName() + " · " + tile->profile.label.toHtmlEscaped());
        if (control->property("sharing").toBool() != active) {
            control->setProperty("sharing", active);
            control->style()->unpolish(control);
            control->style()->polish(control);
        }
    };
    connect(this, &MediaSharing::changed, control, update);
    connect(tile, &Tile::stateChanged, this, update);
    connect(tile->viewOnly, &QAction::toggled, this, [this, tile, update](bool watching) {
        if (watching) leave(tile->session);
        update();
    });
    connect(control, &QToolButton::clicked, this, [this, tile, kind] {
        if (routes[kind].owner && routes[kind].owner == tile->session) {
            if (prompt && pending == kind) prompt->reject();
            stop(kind);
            showStatus();
        } else choose(tile, kind);
    });
    update();
    return control;
}

void MediaSharing::choose(Tile *tile, SheprdrMediaKind kind) {
    if (prompt) {
        prompt->raise();
        prompt->activateWindow();
        return;
    }
    if (!tile->session || !tile->ready() || !enabled[kind]->isChecked()) return;
    auto link = tile->session->mediaSession(kind);
    if (!link || sheprdr_media_status(link.get(), kind).unavailable)
        return showStatus("Reconnect this desktop to enable " + names[kind].toLower() + " sharing.");
    if (!canShare())
        return showStatus("Sharing is off. Sheprdr cannot verify the active session and screen lock. "
                          "Use an unlocked Plasma or GNOME desktop, or run Sheprdr on Hyprland "
                          "with native Wayland lock notifications.");

    auto dialog = new QDialog(this);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle("Share " + names[kind]);
    prompt = dialog;
    asking = tile->session;
    pending = kind;
    auto layout = new QVBoxLayout(dialog);
    const auto &profile = tile->profile;
    auto target = profile.label + " (" + profile.host + ":" + QString::number(profile.port) + ")";
    auto route = routes[kind].destination;
    auto text = route.isEmpty() ? "Share with " + target + "?" :
                                  "Stop sharing with " + route + " and move to " + target + "?";
    auto destination = new QLabel(text);
    destination->setObjectName("destination");
    destination->setTextFormat(Qt::PlainText);
    destination->setWordWrap(true);
    layout->addWidget(destination);
    auto sources = new QComboBox;
    sources->setObjectName("devices");
    sources->setAccessibleName(names[kind]);
    sources->setMinimumWidth(310);
    sources->addItem("Checking devices…");
    sources->setEnabled(false);
    layout->addWidget(sources);
    auto quality = new QComboBox;
    quality->setAccessibleName("Video quality");
    quality->addItems({"Low · 360p at 15 fps", "Balanced · 720p at 30 fps", "High · 1080p at 30 fps"});
    quality->setCurrentIndex(1);
    layout->addWidget(quality);
    quality->setVisible(kind == SHEPRDR_CAMERA);
    if (kind == SHEPRDR_CAMERA) layout->addWidget(new QLabel("Video encoding uses your CPU."));
    auto note = new QLabel("Any app on this desktop can request the selected input until you stop sharing.");
    note->setWordWrap(true);
    layout->addWidget(note);
    auto buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
    auto confirm = buttons->addButton(route.isEmpty() ? "Share " + names[kind] : "Move " + names[kind],
                                      QDialogButtonBox::AcceptRole);
    confirm->setObjectName("share");
    confirm->setEnabled(false);
    buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
    layout->addWidget(buttons);
    connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    connect(confirm, &QPushButton::clicked, dialog, &QDialog::accept);
    connect(dialog, &QDialog::finished, this,
            [this, dialog, link, sources, quality, kind, target, confirm](int result) {
        if (prompt != dialog) return;
        prompt = nullptr;
        auto owner = std::exchange(asking, nullptr);
        lookup.request_stop();
        if (result == QDialog::Accepted && confirm->isEnabled() && canShare() &&
            enabled[kind]->isChecked() && owner->mediaSession(kind) == link) {
            share(owner, link, kind, target, sources->currentData().toString(), presets[quality->currentIndex()]);
        } else showStatus();
    });
    lookup = std::jthread([this, kind, guard = prompt, sources, confirm](std::stop_token stop) {
        auto list = kind == SHEPRDR_CAMERA ? cameras(stop) : microphones(stop);
        QMetaObject::invokeMethod(this, [this, guard, sources, confirm, list] {
            if (!guard || guard != prompt) return;
            sources->clear();
            for (const auto &source : list) sources->addItem(source.label, source.id);
            if (list.isEmpty()) sources->addItem("No device available. Check access and try again.");
            sources->setEnabled(!list.isEmpty());
            confirm->setEnabled(!list.isEmpty());
        });
    });
    dialog->show();
    showStatus();
}

void MediaSharing::share(Session *owner, MediaSession link, SheprdrMediaKind kind,
                         const QString &destination, const QString &device, SheprdrCameraFormat format) {
    if (device.isEmpty()) return showStatus("Select an input and try again.");
    stop(kind);
    // The route keeps the physical device ID locally. The bridge needs only a nonzero token.
    auto grant = kind == SHEPRDR_CAMERA ? sheprdr_media_request_camera(link.get(), 1, format)
                                        : sheprdr_media_request(link.get(), kind, 1);
    if (!grant || !sheprdr_media_permission(link.get(), kind, grant, true))
        return showStatus("Could not share this input. Check the connection and try again.");
    auto &route = routes[kind];
    route.owner = owner;
    route.link = std::move(link);
    route.grant = grant;
    route.destination = destination;
    route.device = device;
    timer.start(40);
    refresh();
}

void MediaSharing::capture(SheprdrMediaKind kind, SheprdrMediaStatus status) {
    auto &route = routes[kind];
    route.source = {};
    route.capture = status.capture;
    if (!route.capture) return;
    // Save this guest open's ID. A late callback must never acquire a new one.
    route.source = std::jthread([this, kind, status, owner = route.owner, link = route.link,
                                 device = route.device](std::stop_token cancel) {
        QString error;
        if (kind == SHEPRDR_MICROPHONE) {
            error = recordMicrophone(cancel, device, status.rate, [&](const int16_t *pcm, size_t count) {
                owner->withRdp([&](auto handle) {
                    sheprdr_rdp_submit_microphone(handle, status.capture, pcm, count, sheprdr_rdp_clock_ms());
                });
            });
        } else {
            uint64_t sequence = 0;
            auto ready = [&] { return sheprdr_media_video_ready(link.get(), status.capture); };
            error = recordCamera(cancel, device, status.video, ready, [&](const uint8_t *bytes, size_t size, bool key) {
                return sheprdr_media_submit_video(link.get(), status.capture, ++sequence, key, bytes, size,
                                                  sheprdr_rdp_clock_ms());
            });
        }
        if (cancel.stop_requested()) return;
        QMetaObject::invokeMethod(this, [this, kind, status, error] {
            if (routes[kind].capture != status.capture) return;
            stop(kind);
            showStatus(error);
        });
    });
}

void MediaSharing::refresh() {
    QString problem;
    bool update = false;
    for (auto kind : kinds) {
        auto &route = routes[kind];
        if (!route.link) continue;
        const auto current = sheprdr_media_status(route.link.get(), kind);
        if (current.grant != route.grant) {
            if (current.unavailable) problem = names[kind] + " unavailable. Reconnect and try again.";
            stop(kind);
            update = true;
            continue;
        }
        if (current.capture != route.capture) capture(kind, current);
        const auto label = stateText(kind, current);
        if (route.state != label) {
            route.state = label;
            update = true;
        }
    }
    if (update) showStatus(problem);
}

void MediaSharing::stop(SheprdrMediaKind kind) {
    auto &route = routes[kind];
    if (!route.link) return;
    sheprdr_media_stop(route.link.get(), kind, route.grant);
    route = {};
    if (!routes[SHEPRDR_CAMERA].link && !routes[SHEPRDR_MICROPHONE].link) timer.stop();
}

void MediaSharing::leave(Session *session) {
    if (!session) return;
    if (prompt && asking == session) prompt->reject();
    for (auto kind : kinds)
        if (routes[kind].owner == session) stop(kind);
    showStatus();
}

void MediaSharing::stopAll() {
    // Revoke both permissions and discard queued input before joining either worker.
    sheprdr_media_stop_all(controller.get());
    if (prompt) prompt->reject();
    for (auto kind : kinds) stop(kind);
    showStatus();
}

void MediaSharing::showStatus(const QString &problem) {
    QStringList lines;
    if (!problem.isEmpty()) lines << problem;
    for (auto kind : kinds) {
        auto &route = routes[kind];
        if (route.link) lines << names[kind] + " · " + route.destination + " · " + route.state;
    }
    if (prompt) lines << names[pending] + " · Awaiting approval";
    status->setText(lines.join("     "));
    setVisible(!lines.isEmpty());
    emit changed();
}
