#include "session.h"
#include <QScopeGuard>
#include <sheprdr_rdp.h>
#include <freerdp/input.h>
#include <freerdp/error.h>
#include <atomic>
#include <mutex>

namespace {
void transmit(SheprdrRDPSession *rdp, const Input &event) {
    auto pointer = [&](int flags) {
        sheprdr_rdp_pointer(rdp, flags, event.position.x(), event.position.y());
    };
    switch (event.kind) {
    case Input::Text: // Text input is only used for Sunshine without SSH.
        return;
    case Input::Key:
        if (event.locks >= 0) sheprdr_rdp_sync_keys(rdp, event.locks);
        sheprdr_rdp_virtual_key(rdp, event.code & 255, event.code & 0x100, event.down, event.repeat);
        break;
    case Input::Move:
        pointer(PTR_FLAGS_MOVE);
        break;
    case Input::Button: {
        static constexpr int buttons[] = {0, PTR_FLAGS_BUTTON1, PTR_FLAGS_BUTTON3, PTR_FLAGS_BUTTON2};
        pointer(buttons[event.code] | (event.down ? PTR_FLAGS_DOWN : 0));
        break;
    }
    case Input::Wheel:
        if (int y = event.scroll.y()) pointer(PTR_FLAGS_WHEEL | (qBound(-255, y, 255) & WheelRotationMask));
        if (int x = event.scroll.x()) pointer(PTR_FLAGS_HWHEEL | (-qBound(-255, x, 255) & WheelRotationMask));
        break;
    }
}

QImage wrapFrame(SheprdrFrame *frame) {
    return QImage(sheprdr_frame_pixels(frame), int(sheprdr_frame_width(frame)),
                  int(sheprdr_frame_height(frame)), sheprdr_frame_stride(frame),
                  QImage::Format_RGB32, [](void *ptr) {
                      sheprdr_frame_release(static_cast<SheprdrFrame *>(ptr));
                  }, frame);
}
}

void Session::rdp() {
    const auto token = stop.get_token();
    const QString endpoint = QString("rdp/%1/%2").arg(profile.host.toLower()).arg(profile.port);
    auto pin = store.read(endpoint, token);
    if (!profile.pin.isEmpty()) {
        if (!pin.isEmpty() && pin != profile.pin) throw QString("The configured certificate changed.");
        pin = profile.pin;
    }
    QByteArray host = profile.host.toUtf8(), user = profile.username.toUtf8(), password;
    bool entered = false;
    while (!stopping()) {
        const QString account = "login/" + endpoint + "/" + pin + "/" + profile.username;
        if (!pin.isEmpty() && !user.isEmpty() && password.isEmpty()) {
            if (!replacePassword) password = store.read(account, token);
            if (password.isEmpty()) {
                password = ask("Password for " + profile.username, "Sign in", true);
                entered = true;
            }
        }
        if (stopping()) return;
        SheprdrRDPOptions options{};
        options.host = host.constData();
        options.port = profile.port;
        options.width = profile.size.width();
        options.height = profile.size.height();
        options.generation = 1;
        // Negotiate RDPSND at connection time. The sink discards muted PCM.
        options.audio.context = &audio;
        options.audio.receive = [](void *context, const int16_t *samples, size_t count,
                                   uint32_t rate, uint16_t channels) {
            static_cast<DesktopAudio *>(context)->append(samples, count, rate, channels);
        };
        options.username = user.isEmpty() ? nullptr : user.constData();
        options.password = password.isEmpty() ? nullptr : password.constData();
        options.certificate_sha256 = pin.isEmpty() ? nullptr : pin.constData();
        // Only negotiate opted-in inputs after trust. The handle borrows the
        // link, which must also outlive callbacks from the last capture.
        MediaSession link;
        if (!pin.isEmpty() && (channels.microphone || channels.camera)) {
            static std::atomic_uint64_t generation = 0;
            auto raw = sheprdr_media_connect(channels.controller.get(), profile.id.toUtf8(), ++generation);
            if (!raw) throw QString("Could not prepare microphone or camera sharing.");
            link.reset(raw, [keep = channels.controller](auto *s) { sheprdr_media_session_destroy(s); });
            if (channels.microphone) options.microphone = raw;
            if (channels.camera) options.camera = raw;
        }
        // FreeRDP 3.33.1 lazily fills its process-wide socket method tables
        // during the first handshake. Only one worker may initialize them.
        static std::atomic_bool initialized = false;
        static std::timed_mutex firstConnection;
        std::unique_lock gate(firstConnection, std::defer_lock);
        while (!initialized && !gate.try_lock_for(std::chrono::milliseconds(25)))
            if (stopping()) return;
        if (stopping()) return;
        using Handle = std::unique_ptr<SheprdrRDPSession, decltype(&sheprdr_rdp_destroy)>;
        // Keep the prototype's explicit certificate approval on the first handshake.
        auto start = pin.isEmpty() || profile.clipboardMode == "none"
            ? sheprdr_rdp_start_tile : sheprdr_rdp_start;
        Handle handle(start(&options), sheprdr_rdp_destroy);
        auto detach = qScopeGuard([this] {
            QMutexLocker lock(&rdpLock);
            rdpHandle = nullptr;
            media.reset();
        });
        if (!handle) throw QString("Could not start FreeRDP.");

        quint64 revision = 0;
        bool ready = false;
        while (!stopping()) {
            auto state = sheprdr_rdp_status(handle.get());
            if (state.phase == SHEPRDR_RDP_FAILED || state.phase == SHEPRDR_RDP_STOPPED) {
                if (gate.owns_lock()) gate.unlock();
                const auto failure = sheprdr_rdp_certificate_failure(handle.get());
                if (failure.certificate_changed) throw QString("RDP certificate changed. Connection blocked.");
                if (failure.certificate_outside_validity) throw QString("RDP certificate is outside its validity period.");
                if (failure.first_use_sha256 && pin.isEmpty()) {
                    pin = failure.first_use_sha256;
                    handle.reset();
                    trust(QByteArray::fromHex(pin));
                    store.write(endpoint, pin, token);
                    break;
                }
                if (!ready && !user.isEmpty() && !entered &&
                    (state.protocol_error == FREERDP_ERROR_AUTHENTICATION_FAILED ||
                     state.protocol_error == FREERDP_ERROR_CONNECT_WRONG_PASSWORD ||
                     state.protocol_error == FREERDP_ERROR_CONNECT_LOGON_FAILURE)) {
                    handle.reset();
                    password = ask("Sign-in failed. Enter the password for " + profile.username, "Sign in", true);
                    entered = true;
                    break;
                }
                if (state.protocol_error == FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS)
                    throw QString("This server requires a username in config.toml.");
                switch (state.protocol_error) {
                case FREERDP_ERROR_DNS_ERROR:
                case FREERDP_ERROR_DNS_NAME_NOT_FOUND:
                case FREERDP_ERROR_CONNECT_FAILED:
                case FREERDP_ERROR_CONNECT_TRANSPORT_FAILED:
                case FREERDP_ERROR_CONNECT_ACTIVATION_TIMEOUT:
                case FREERDP_ERROR_CONNECT_TARGET_BOOTING:
                    transient = true;
                    throw QString("RDP network connection lost.");
                default:
                    throw QString("RDP disconnected. Check the server and sign-in details.");
                }
            }
            if (state.phase == SHEPRDR_RDP_READY) {
                if (gate.owns_lock()) {
                    initialized = true;
                    gate.unlock();
                }
                if (!ready && entered) store.write(account, password, token);
                if (!ready) {
                    QMutexLocker lock(&rdpLock);
                    rdpHandle = handle.get();
                    media = link;
                    ready = true;
                }
                if (auto frame = sheprdr_rdp_snapshot(handle.get(), revision)) {
                    revision = sheprdr_frame_revision(frame);
                    publish(wrapFrame(frame), QStringLiteral("Software"));
                }
            }
            for (const auto &input : pending(12)) transmit(handle.get(), input);
        }
        if (ready && stopping()) {
            for (const auto &input : pending(0)) transmit(handle.get(), input);
            sheprdr_rdp_finish_input(handle.get());
        }
    }
}
