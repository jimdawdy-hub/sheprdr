#define _GNU_SOURCE
#include "client.h"
#include "data-control.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

enum { event_capacity = 64, outgoing_capacity = 8, offer_capacity = 16, timeout_ms = 3000 };

static const char *const text_mimes[] = {
    "text/plain;charset=utf-8", "text/plain;charset=UTF-8", "UTF8_STRING", "text/plain"
};
#define MIME_COUNT (sizeof(text_mimes) / sizeof(text_mimes[0]))

struct clip_offer {
    struct ClipClient *client;
    struct ext_data_control_offer_v1 *proxy;
    struct clip_offer *next;
    size_t preference;
    bool ours;
};

struct clip_source {
    struct ClipClient *client;
    struct ext_data_control_source_v1 *proxy;
    size_t length;
    char text[];
};

struct transfer {
    int fd;
    size_t length, offset;
    char *bytes;
    int64_t deadline;
};

struct clip_event {
    bool is_text;
    char *text;
    size_t length;
};

struct ClipClient {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_seat *seat;
    struct ext_data_control_manager_v1 *manager;
    struct ext_data_control_device_v1 *device;
    struct ext_data_control_offer_v1 *offer;
    struct clip_offer *offers;
    size_t offer_count;
    struct clip_source *source;
    char *marker;
    size_t limit;
    unsigned seat_count;
    uint32_t seat_name, manager_name;
    bool armed, failed;
    struct transfer incoming;
    struct transfer outgoing[outgoing_capacity];
    struct clip_event events[event_capacity];
    size_t next, count;
};

static int64_t now_ms(void) {
    struct timespec status = {0};
    clock_gettime(CLOCK_MONOTONIC, &status);
    return (int64_t)status.tv_sec * 1000 + status.tv_nsec / 1000000;
}

static bool nonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

static void release_transfer(struct transfer *transfer) {
    if (transfer->fd >= 0) close(transfer->fd);
    free(transfer->bytes);
    *transfer = (struct transfer){.fd = -1};
}

static void queue_event(struct ClipClient *client, struct clip_event event) {
    if (client->count == event_capacity) {
        free(event.text);
        client->failed = true;
        return;
    }
    client->events[(client->next + client->count++) % event_capacity] = event;
}


static void receive_mime(void *data, struct ext_data_control_offer_v1 *proxy, const char *mime) {
    (void)proxy;
    struct clip_offer *offer = data;
    if (strcmp(mime, offer->client->marker) == 0) {
        offer->ours = true;
    }
    for (size_t i = 0; i < offer->preference; i++) {
        if (strcmp(mime, text_mimes[i]) == 0) {
            offer->preference = i;
            break;
        }
    }
}

static const struct ext_data_control_offer_v1_listener offer_listener = {.offer = receive_mime};

static void drop_offer(struct ext_data_control_offer_v1 *proxy) {
    if (proxy == NULL) return;
    struct clip_offer *offer = ext_data_control_offer_v1_get_user_data(proxy);
    if (!offer) {
        ext_data_control_offer_v1_destroy(proxy);
        return;
    }
    struct clip_offer **link = &offer->client->offers;
    while (*link != offer) link = &(*link)->next;
    *link = offer->next;
    offer->client->offer_count--;
    ext_data_control_offer_v1_destroy(proxy);
    free(offer);
}

static void discard_input(struct ClipClient *client) {
    release_transfer(&client->incoming);
    drop_offer(client->offer);
    client->offer = NULL;
}

static void device_offer(void *data, struct ext_data_control_device_v1 *device,
                         struct ext_data_control_offer_v1 *proxy) {
    (void)device;
    struct ClipClient *client = data;
    struct clip_offer *offer = client->offer_count < offer_capacity ? malloc(sizeof(*offer)) : NULL;
    if (!offer) {
        ext_data_control_offer_v1_destroy(proxy);
        client->failed = true;
        return;
    }
    *offer = (struct clip_offer){
        .client = client, .proxy = proxy, .next = client->offers, .preference = MIME_COUNT,
    };
    client->offers = offer;
    client->offer_count++;
    ext_data_control_offer_v1_add_listener(proxy, &offer_listener, offer);
}

static void selection(void *data, struct ext_data_control_device_v1 *device,
                      struct ext_data_control_offer_v1 *proxy) {
    (void)device;
    struct ClipClient *client = data;
    struct clip_offer *offer = proxy == NULL ? NULL : ext_data_control_offer_v1_get_user_data(proxy);
    discard_input(client);
    if (!client->armed || (offer && offer->ours)) {
        drop_offer(proxy);
        return;
    }
    queue_event(client, (struct clip_event){0});
    if (!offer || offer->preference == MIME_COUNT) {
        drop_offer(proxy);
        return;
    }
    int pipe_fd[2];
    if (pipe2(pipe_fd, O_CLOEXEC) != 0) {
        drop_offer(proxy);
        return;
    }
    char *bytes = malloc(client->limit + 1);
    if (!bytes || !nonblocking(pipe_fd[0])) {
        free(bytes);
        close(pipe_fd[0]);
        close(pipe_fd[1]);
        drop_offer(proxy);
        return;
    }
    client->offer = proxy;
    client->incoming = (struct transfer){
        .fd = pipe_fd[0], .bytes = bytes, .deadline = now_ms() + timeout_ms
    };
    ext_data_control_offer_v1_receive(proxy, text_mimes[offer->preference], pipe_fd[1]);
    close(pipe_fd[1]);
}

static void primary(void *data, struct ext_data_control_device_v1 *device,
                    struct ext_data_control_offer_v1 *proxy) {
    (void)data;
    (void)device;
    drop_offer(proxy);
}

static void finished(void *data, struct ext_data_control_device_v1 *device) {
    (void)device;
    ((struct ClipClient *)data)->failed = true;
}

static const struct ext_data_control_device_v1_listener device_listener = {
    .data_offer = device_offer, .selection = selection, .finished = finished,
    .primary_selection = primary,
};

static void registry_add(void *data, struct wl_registry *registry, uint32_t name,
                         const char *interface, uint32_t version) {
    (void)version;
    struct ClipClient *client = data;
    if (strcmp(interface, wl_seat_interface.name) == 0) {
        if (++client->seat_count != 1) {
            client->failed = true;
            return;
        }
        client->seat_name = name;
        client->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    } else if (!client->manager && strcmp(interface, ext_data_control_manager_v1_interface.name) == 0) {
        client->manager_name = name;
        client->manager = wl_registry_bind(registry, name, &ext_data_control_manager_v1_interface, 1);
    }
}

static void registry_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    struct ClipClient *client = data;
    if (name == client->manager_name || name == client->seat_name) client->failed = true;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_add, .global_remove = registry_remove,
};

static void synchronized(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)callback;
    (void)serial;
    *(bool *)data = true;
}

static const struct wl_callback_listener sync_listener = {.done = synchronized};

static bool bind_roundtrip(struct ClipClient *client, int wake) {
    bool done = false;
    struct wl_callback *sync = wl_display_sync(client->display);
    if (!sync) return false;
    wl_callback_add_listener(sync, &sync_listener, &done);
    const int64_t deadline = now_ms() + timeout_ms;
    while (!done) {
        const int64_t remaining = deadline - now_ms();
        if (remaining <= 0 || clip_poll(client, wake, (int)remaining) != 0) break;
    }
    wl_callback_destroy(sync);
    return done && !client->failed;
}

ClipClient *clip_open(const char *display, const char *marker, size_t limit, int wake) {
    struct ClipClient *client = calloc(1, sizeof(*client));
    if (!client) return NULL;
    client->incoming.fd = -1;
    for (size_t i = 0; i < outgoing_capacity; i++) client->outgoing[i].fd = -1;
    client->limit = limit;
    client->marker = strdup(marker);
    client->display = wl_display_connect(display);
    if (!client->marker || !client->display) goto fail;
    client->registry = wl_display_get_registry(client->display);
    if (!client->registry) goto fail;
    wl_registry_add_listener(client->registry, &registry_listener, client);
    if (!bind_roundtrip(client, wake) || !client->manager || !client->seat) {
        goto fail;
    }
    client->device = ext_data_control_manager_v1_get_data_device(client->manager, client->seat);
    if (!client->device) goto fail;
    ext_data_control_device_v1_add_listener(client->device, &device_listener, client);
    if (!bind_roundtrip(client, wake)) goto fail;
    client->armed = true;
    return client;

fail:
    clip_close(client);
    return NULL;
}

static void free_source(struct clip_source *source) {
    ext_data_control_source_v1_destroy(source->proxy);
    free(source);
}

static void source_send(void *data, struct ext_data_control_source_v1 *proxy,
                        const char *mime, int32_t fd) {
    (void)proxy;
    struct clip_source *source = data;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 || !nonblocking(fd) ||
        (strcmp(mime, text_mimes[0]) != 0 && strcmp(mime, text_mimes[3]) != 0) || source->length == 0) {
        close(fd);
        return;
    }
    for (size_t i = 0; i < outgoing_capacity; i++) {
        struct transfer *sending = &source->client->outgoing[i];
        if (sending->fd < 0) {
            char *contents = malloc(source->length);
            if (!contents) break;
            memcpy(contents, source->text, source->length);
            *sending = (struct transfer){.fd = fd, .length = source->length, .bytes = contents};
            return;
        }
    }
    close(fd);
}

static void cancelled(void *data, struct ext_data_control_source_v1 *proxy) {
    (void)proxy;
    struct clip_source *source = data;
    if (source == source->client->source) source->client->source = NULL;
    free_source(source);
}

static const struct ext_data_control_source_v1_listener source_listener = {
    .send = source_send, .cancelled = cancelled,
};

bool clip_own(ClipClient *client, const char *text, size_t length) {
    struct clip_source *source = malloc(sizeof(*source) + length);
    if (!source) return false;
    source->client = client;
    source->length = length;
    memcpy(source->text, text, length);
    source->proxy = ext_data_control_manager_v1_create_data_source(client->manager);
    if (!source->proxy) {
        free(source);
        return false;
    }
    ext_data_control_source_v1_add_listener(source->proxy, &source_listener, source);
    ext_data_control_source_v1_offer(source->proxy, text_mimes[0]);
    ext_data_control_source_v1_offer(source->proxy, text_mimes[3]);
    // This unique offer type identifies the current process's own selections.
    ext_data_control_source_v1_offer(source->proxy, client->marker);
    ext_data_control_device_v1_set_selection(client->device, source->proxy);
    if (client->source) free_source(client->source);
    client->source = source;
    return wl_display_flush(client->display) >= 0 || errno == EAGAIN;
}

void clip_close(ClipClient *client) {
    discard_input(client);
    while (client->offers) drop_offer(client->offers->proxy);
    for (size_t i = 0; i < outgoing_capacity; i++) release_transfer(&client->outgoing[i]);
    for (size_t i = 0; i < client->count; i++) free(client->events[(client->next + i) % event_capacity].text);
    if (client->source) free_source(client->source);
    if (client->device) ext_data_control_device_v1_destroy(client->device);
    if (client->manager) ext_data_control_manager_v1_destroy(client->manager);
    if (client->seat) wl_seat_destroy(client->seat);
    if (client->registry) wl_registry_destroy(client->registry);
    if (client->display) wl_display_disconnect(client->display);
    free(client->marker);
    free(client);
}

int clip_next(ClipClient *client, char **text, size_t *length) {
    if (!client->count) return 0;
    struct clip_event event = client->events[client->next];
    client->next = (client->next + 1) % event_capacity;
    client->count--;
    if (!event.is_text) return 1;
    *text = event.text;
    *length = event.length;
    return 2;
}

bool clip_pending(ClipClient *client) {
    return client->incoming.fd >= 0 || client->count != 0;
}

static void read_input(ClipClient *client) {
    struct transfer *incoming = &client->incoming;
    ssize_t count = read(incoming->fd, incoming->bytes + incoming->length,
                         client->limit + 1 - incoming->length);
    if (count < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (count > 0) {
        incoming->length += (size_t)count;
        incoming->deadline = now_ms() + timeout_ms;
        if (incoming->length <= client->limit) return;
    } else if (count == 0) {
        queue_event(client, (struct clip_event){
            .is_text = true, .text = incoming->bytes, .length = incoming->length
        });
        incoming->bytes = NULL;
    }
    discard_input(client);
}

static void write_output(struct transfer *sending) {
    ssize_t count = write(sending->fd, sending->bytes + sending->offset,
                          sending->length - sending->offset);
    if (count < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (count > 0) {
        sending->offset += (size_t)count;
        if (sending->offset < sending->length) return;
    }
    release_transfer(sending);
}

int clip_poll(ClipClient *client, int wake, int milliseconds) {
    while (wl_display_prepare_read(client->display) != 0) {
        if (wl_display_dispatch_pending(client->display) < 0 || client->failed) return -1;
    }
    int flush = wl_display_flush(client->display);
    if (flush < 0 && errno != EAGAIN) {
        wl_display_cancel_read(client->display);
        return -1;
    }
    struct pollfd fds[3 + outgoing_capacity] = {
        {.fd = wl_display_get_fd(client->display), .events = POLLIN | (flush < 0 ? POLLOUT : 0)},
        {.fd = wake, .events = POLLIN}, {.fd = client->incoming.fd, .events = POLLIN}
    };
    for (size_t i = 0; i < outgoing_capacity; i++) {
        fds[3 + i] = (struct pollfd){.fd = client->outgoing[i].fd, .events = POLLOUT};
    }
    int ready = poll(fds, 3 + outgoing_capacity, client->count ? 0 : milliseconds);
    if (ready > 0 && (fds[0].revents & POLLIN)) {
        if (wl_display_read_events(client->display) < 0 || wl_display_dispatch_pending(client->display) < 0) {
            return -1;
        }
    } else {
        wl_display_cancel_read(client->display);
    }
    if (client->failed || (ready < 0 && errno != EINTR) ||
        (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL))) return -1;
    int64_t now = now_ms();
    if (client->incoming.fd >= 0) {
        if (now >= client->incoming.deadline) discard_input(client);
        else if (fds[2].fd == client->incoming.fd && fds[2].revents) read_input(client);
    }
    for (size_t i = 0; i < outgoing_capacity; i++) {
        struct transfer *sending = &client->outgoing[i];
        if (sending->fd >= 0 && fds[3 + i].fd == sending->fd && fds[3 + i].revents) {
            // Closing a live reader's pipe halfway through looks like a successful
            // paste to that reader. The fixed slots bound retained transfer data.
            write_output(sending);
        }
    }
    return (fds[1].revents & POLLIN) ? 1 : 0;
}
