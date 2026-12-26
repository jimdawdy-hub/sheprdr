#include "moonlight_ipc.h"

#include <errno.h>
#include <string.h>
#include <sys/socket.h>

static bool copy_string(char *destination, size_t capacity, const char *value) {
    if (!value) return false;
    const size_t length = strnlen(value, capacity);
    if (length == capacity) return false;
    memcpy(destination, value, length + 1);
    return true;
}

bool ml_pack_start(const SheprdrMoonlightOptions *options, MlStart *start) {
    if (!options || !options->key || !options->iv || !options->generation ||
        !options->width || options->width > 8192 || !options->height || options->height > 8192 ||
        !options->fps || !options->bitrate || options->bitrate > INT32_MAX ||
        options->server_codec_modes > INT32_MAX) return false;
    *start = (MlStart){
        .generation = options->generation, .bitrate = options->bitrate, .codec_modes = options->server_codec_modes,
        .width = options->width, .height = options->height, .fps = options->fps, .has_gfe = options->gfe_version != NULL,
    };
    if (!copy_string(start->host, sizeof(start->host), options->host) || !start->host[0] ||
        !copy_string(start->version, sizeof(start->version), options->app_version) ||
        !copy_string(start->url, sizeof(start->url), options->rtsp_url) ||
        (start->has_gfe && !copy_string(start->gfe, sizeof(start->gfe), options->gfe_version))) return false;
    memcpy(start->key, options->key, sizeof(start->key));
    memcpy(start->iv, options->iv, sizeof(start->iv));
    return true;
}

bool ml_unpack_start(const MlStart *start, SheprdrMoonlightOptions *options) {
    if (start->host[sizeof(start->host) - 1] || start->version[sizeof(start->version) - 1] ||
        start->url[sizeof(start->url) - 1] || start->gfe[sizeof(start->gfe) - 1]) return false;
    *options = (SheprdrMoonlightOptions){
        .host = start->host, .app_version = start->version, .gfe_version = start->has_gfe ? start->gfe : NULL,
        .rtsp_url = start->url, .server_codec_modes = start->codec_modes, .width = start->width,
        .height = start->height, .fps = start->fps, .bitrate = start->bitrate, .generation = start->generation,
        .key = start->key, .iv = start->iv,
    };
    return true;
}

static bool valid_header(MlHeader h) {
    switch (h.kind) {
    case ML_START: return h.size == sizeof(MlStart);
    case ML_STATUS: return h.size == sizeof(SheprdrMoonlightStatus);
    case ML_VIDEO: return h.size > 0 && h.size <= 8 * 1024 * 1024 && h.flags <= 1;
    case ML_KEY: return h.size == 0 && h.value <= UINT16_MAX && h.flags <= 0x1ff;
    case ML_TEXT: return h.size > 0 && h.size <= 1024 * 1024;
    case ML_POINTER:
    case ML_SCROLL: return h.size == 0 && h.value <= UINT16_MAX && h.flags <= UINT16_MAX;
    case ML_BUTTON: return h.size == 0 && h.value <= UINT8_MAX && h.flags <= 1;
    case ML_PAUSE: return h.size == 0 && h.value <= 1;
    case ML_KEYFRAME: return h.size == 0;
    case ML_AUDIO: return h.size == 0 && h.value <= 1 && h.flags != 0;
    case ML_PCM: return h.value != 0 && h.size && h.size % (ML_AUDIO_CHANNELS * sizeof(int16_t)) == 0 &&
                        h.size <= ML_AUDIO_FRAMES * ML_AUDIO_CHANNELS * sizeof(int16_t);
    default: return false;
    }
}

static bool write_all(int fd, const uint8_t *bytes, size_t size) {
    while (size) {
        ssize_t sent = send(fd, bytes, size, MSG_NOSIGNAL);
        if (sent < 0 && errno == EINTR) continue;
        if (sent <= 0) return false;
        size -= (size_t)sent;
        bytes += sent;
    }
    return true;
}

bool ml_send(int fd, MlHeader header, const void *body) {
    return valid_header(header) && (!header.size || body) &&
        write_all(fd, (const uint8_t *)&header, sizeof(header)) && write_all(fd, body, header.size);
}

bool ml_read_body(int fd, void *body, size_t size) {
    uint8_t *bytes = body;
    while (size) {
        ssize_t count = recv(fd, bytes, size, 0);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return false;
        size -= (size_t)count;
        bytes += count;
    }
    return true;
}

bool ml_read_header(int fd, MlHeader *header) {
    return ml_read_body(fd, header, sizeof(*header)) && valid_header(*header);
}
