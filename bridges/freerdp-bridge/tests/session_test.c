#define _POSIX_C_SOURCE 200809L
#include "sheprdr_rdp.h"

#include <arpa/inet.h>
#include <freerdp/addin.h>
#include <freerdp/channels/disp.h>
#include <freerdp/client/channels.h>
#include <freerdp/error.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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

static void test_error_details_without_a_live_session(void) {
    const SheprdrRDPError failure = sheprdr_rdp_error(0x00020005); // DNS_NAME_NOT_FOUND
    CHECK(failure.message && strstr(failure.message, "DNS"));
    CHECK(failure.category && strcmp(failure.category, "config") == 0);
}

static void test_unknown_error_classes_have_no_shared_diagnostic(void) {
    const SheprdrRDPError unknown = sheprdr_rdp_error(UINT32_MAX);
    CHECK(!unknown.message && !unknown.category);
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

// The loopback TLS fixture stops after the first application message.
static void check_certificate(int port, const char *expected, const char *mode, bool nla) {
    const bool first = strcmp(mode, "first") == 0;
    const bool changed = strcmp(mode, "changed") == 0;
    const bool needs_credentials = strcmp(mode, "missing") == 0;
    const bool supply_credentials = nla && !needs_credentials;
    const SheprdrRDPOptions options = {
        .host = "127.0.0.1", .port = (uint16_t)port, .width = 800, .height = 600, .generation = 1,
        .username = supply_credentials ? "LAB\\fixture" : NULL,
        .password = supply_credentials ? "test-only" : NULL,
        .certificate_sha256 = first ? NULL : changed ?
            "0000000000000000000000000000000000000000000000000000000000000000" : expected,
    };
    SheprdrRDPSession *session = sheprdr_rdp_start(&options);
    CHECK(session != NULL);
    if (strcmp(mode, "trusted") == 0) {
        CHECK(getchar() == 'Y'); // The TLS peer received encrypted RDP application data.
        sheprdr_rdp_destroy(session);
        return;
    }
    const double limit = monotonic_seconds() + 20;
    const struct timespec interval = { .tv_nsec = 10000000 };
    while (sheprdr_rdp_status(session).phase == SHEPRDR_RDP_CONNECTING && monotonic_seconds() < limit)
        nanosleep(&interval, NULL);
    CHECK(sheprdr_rdp_status(session).phase == SHEPRDR_RDP_FAILED);
    if (needs_credentials)
        CHECK(sheprdr_rdp_status(session).protocol_error == FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS);
    const SheprdrRDPCertificateFailure failure = sheprdr_rdp_certificate_failure(session);
    CHECK(failure.certificate_changed == changed);
    CHECK(!failure.certificate_outside_validity);
    if (first) {
        CHECK(failure.first_use_sha256 && strcmp(failure.first_use_sha256, expected) == 0);
    } else {
        CHECK(failure.first_use_sha256 == NULL);
    }
    sheprdr_rdp_destroy(session);
}

int main(int argc, char **argv) {
    if (argc == 5) {
        check_certificate(atoi(argv[1]), argv[2], argv[3], strcmp(argv[4], "nla") == 0);
        return 0;
    }
    CHECK(freerdp_channels_load_static_addin_entry(DISP_CHANNEL_NAME, NULL, NULL,
                                                  FREERDP_ADDIN_CHANNEL_DYNAMIC) != NULL);
    test_error_details_without_a_live_session();
    test_unknown_error_classes_have_no_shared_diagnostic();
    test_connect_can_be_canceled_before_handshake();
    test_invalid_connection_options_are_rejected();
    return 0;
}
