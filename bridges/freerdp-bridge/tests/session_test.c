#define _POSIX_C_SOURCE 200809L
#include "sheprdr_rdp.h"

#include <arpa/inet.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define CHECK(condition)                                                         \
    do {                                                                         \
        if (!(condition)) {                                                      \
            fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
            exit(1);                                                             \
        }                                                                        \
    } while (0)

static double monotonic_seconds(void) {
    struct timespec now;
    CHECK(clock_gettime(CLOCK_MONOTONIC, &now) == 0);
    return now.tv_sec + now.tv_nsec / 1e9;
}

static void test_connect_can_be_canceled_before_handshake(void) {
    const int listener = socket(AF_INET, SOCK_STREAM, 0);
    CHECK(listener >= 0);
    struct sockaddr_in address = {
        .sin_family = AF_INET,
    };
    CHECK(inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1);
#ifdef __APPLE__
    address.sin_len = sizeof(address);
#endif
    CHECK(bind(listener, (const struct sockaddr *)&address, sizeof(address)) == 0);
    CHECK(listen(listener, 1) == 0);
    socklen_t address_length = sizeof(address);
    CHECK(getsockname(listener, (struct sockaddr *)&address, &address_length) == 0);

    const SheprdrRDPOptions options = {
        .host = "127.0.0.1", .port = ntohs(address.sin_port),
        .width = 1280, .height = 800, .generation = 1,
    };
    SheprdrRDPSession *session = sheprdr_rdp_start(&options);
    CHECK(session != NULL);
    struct pollfd incoming = {.fd = listener, .events = POLLIN};
    CHECK(poll(&incoming, 1, 3000) == 1);
    const int client = accept(listener, NULL, NULL);
    CHECK(client >= 0);
    CHECK(sheprdr_rdp_status(session).phase == SHEPRDR_RDP_CONNECTING);
    CHECK(sheprdr_rdp_snapshot(session, 0) == NULL);
    CHECK(!sheprdr_rdp_key(session, 0x1e, true, false));

    const double started = monotonic_seconds();
    sheprdr_rdp_stop(session);
    CHECK(sheprdr_rdp_status(session).phase == SHEPRDR_RDP_STOPPED);
    CHECK(monotonic_seconds() - started < 2.0);
    CHECK(sheprdr_rdp_snapshot(session, 0) == NULL);
    sheprdr_rdp_destroy(session);
    close(client);
    close(listener);
}

static void test_invalid_connection_options_are_rejected(void) {
    SheprdrRDPOptions invalid = {
        .host = "127.0.0.1", .port = 3389, .width = 1280, .height = 800,
        .generation = 1, .certificate_sha256 = "invalid",
    };
    CHECK(sheprdr_rdp_start(&invalid) == NULL);
    invalid.certificate_sha256 = NULL;
    invalid.width = 0;
    CHECK(sheprdr_rdp_start(&invalid) == NULL);
    invalid.width = 1280;
    invalid.generation = 0;
    CHECK(sheprdr_rdp_start(&invalid) == NULL);
}

int main(void) {
    test_connect_can_be_canceled_before_handshake();
    test_invalid_connection_options_are_rejected();
    return 0;
}
