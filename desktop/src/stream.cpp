#include "session.h"
#include "sunshine.h"
#include "video.h"
#include <sheprdr_moonlight.h>
#include <winpr/input.h>
#include <QSet>

namespace {
using Handle = std::unique_ptr<SheprdrMoonlightSession, decltype(&sheprdr_moonlight_destroy)>;

Handle launch(const Profile &profile, const Stream &stream) {
    const auto host = profile.host.toUtf8();
    const auto &server = stream.server;
    SheprdrMoonlightOptions options{};
    options.host = host.constData();
    options.app_version = server.appVersion.constData();
    options.gfe_version = server.gfeVersion.isEmpty() ? nullptr : server.gfeVersion.constData();
    options.rtsp_url = stream.url.constData();
    options.server_codec_modes = server.codecs;
    options.width = profile.size.width();
    options.height = profile.size.height();
    options.fps = profile.fps;
    options.bitrate = 20000;
    options.generation = 1;
    options.key = reinterpret_cast<const uint8_t *>(stream.key.constData());
    options.iv = reinterpret_cast<const uint8_t *>(stream.iv.constData());
    return Handle(sheprdr_moonlight_start(&options), sheprdr_moonlight_destroy);
}

int modifier(int key) {
    switch (key & 255) {
    case VK_LSHIFT: case VK_RSHIFT: return 1;
    case VK_LCONTROL: case VK_RCONTROL: return 2;
    case VK_LMENU: case VK_RMENU: return 4;
    case VK_LWIN: case VK_RWIN: return 8;
    default: return 0;
    }
}

bool transmit(SheprdrMoonlightSession *session, const Input &input, QSet<int> &held) {
    if (input.kind == Input::Text)
        return sheprdr_moonlight_text(session, input.text.constData(), input.text.size());
    if (input.kind == Input::Key) {
        if (input.down) held.insert(input.code);
        else held.remove(input.code);
        int modifiers = (input.code & KBDEXT) ? 0x10 : 0;
        for (int key : std::as_const(held)) modifiers |= modifier(key);
        return sheprdr_moonlight_key(session, (input.code & 255) | 0x8000, input.down, modifiers);
    }
    if (!sheprdr_moonlight_pointer(session, input.position.x(), input.position.y())) return false;
    if (input.kind == Input::Button) return sheprdr_moonlight_button(session, input.code, input.down);
    if (input.kind == Input::Wheel)
        return sheprdr_moonlight_scroll(session, qBound(-32767, input.scroll.y(), 32767),
                                        -qBound(-32767, input.scroll.x(), 32767));
    return true;
}
}

void Session::sunshine() {
    auto decoder = createDecoder();
    auto stream = prepareStream();
    if (stopping()) return;
    auto session = launch(profile, stream);
    if (!session) throw QString("Cannot start the Moonlight helper.");
    QSet<int> held;
    bool streamingAudio = false;
    while (!stopping()) {
        if (const bool enabled = listening.load(); enabled != streamingAudio) {
            SheprdrMoonlightAudio receive = [](void *context, const int16_t *samples, size_t count) {
                static_cast<DesktopAudio *>(context)->append(samples, count, 48000, 2);
            };
            sheprdr_moonlight_set_audio(session.get(), enabled ? receive : nullptr, enabled ? &audio : nullptr);
            streamingAudio = enabled;
        }
        auto state = sheprdr_moonlight_status(session.get());
        if (state.phase == SHEPRDR_MOONLIGHT_FAILED || state.phase == SHEPRDR_MOONLIGHT_STOPPED) {
            switch (state.error_code) {
            case -100: case -101: // No video or incomplete frames.
            case ETIMEDOUT: case ECONNREFUSED: case EHOSTUNREACH:
            case ENETUNREACH: case ECONNRESET: case EPIPE:
                transient = state.phase == SHEPRDR_MOONLIGHT_FAILED;
            }
            throw QString("Sunshine stream ended (%1).").arg(state.error_code);
        }
        using Frame = std::unique_ptr<SheprdrMoonlightFrame, decltype(&sheprdr_moonlight_frame_free)>;
        Frame frame(sheprdr_moonlight_take_frame(session.get()), sheprdr_moonlight_frame_free);
        if (frame) {
            auto data = sheprdr_moonlight_frame_data(frame.get());
            auto length = sheprdr_moonlight_frame_size(frame.get());
            auto image = decoder->decode(QByteArrayView(data, qsizetype(length)));
            if (image.isNull()) sheprdr_moonlight_request_keyframe(session.get());
            else publish(std::move(image), decoder->name());
        }
        for (const auto &input : pending(frame ? 0 : 5)) {
            if (!transmit(session.get(), input, held)) throw QString("Sunshine input connection closed.");
        }
    }
    for (const auto &input : pending(0)) transmit(session.get(), input, held);
    sheprdr_moonlight_begin_stop(session.get());
}
