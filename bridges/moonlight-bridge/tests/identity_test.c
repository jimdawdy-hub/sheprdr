#include "sheprdr_sunshine.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(condition)                                                        \
    do {                                                                        \
        if (!(condition)) {                                                     \
            fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
            exit(1);                                                            \
        }                                                                       \
    } while (0)

static void test_aes128_ecb_matches_external_test_vector(void) {
    const uint8_t key[16] = {0};
    const uint8_t input[16] = {0};
    const uint8_t expected[16] = {
        0x66, 0xe9, 0x4b, 0xd4, 0xef, 0x8a, 0x2c, 0x3b,
        0x88, 0x4c, 0xfa, 0x59, 0xca, 0x34, 0x2b, 0x2e,
    };
    uint8_t encrypted[16];
    CHECK(sheprdr_sunshine_aes128(key, input, sizeof(input), encrypted, true));
    CHECK(memcmp(encrypted, expected, sizeof(expected)) == 0);
    uint8_t clear[16];
    CHECK(sheprdr_sunshine_aes128(key, encrypted, sizeof(encrypted), clear, false));
    CHECK(memcmp(clear, input, sizeof(input)) == 0);
    CHECK(!sheprdr_sunshine_aes128(key, input, 15, encrypted, true));
}

static void test_client_identity_round_trips_and_signs_the_challenge(void) {
    const char *password = "disposable-test-passphrase";
    const uint8_t challenge[16] = {2, 9, 0, 255, 42};
    SheprdrBytes pkcs12 = {0}, pem = {0}, der = {0}, proof = {0}, signature = {0};
    CHECK(sheprdr_sunshine_identity(password, &pkcs12, &pem));
    CHECK(pkcs12.length > 2048 && pem.length > 512);
    CHECK(sheprdr_sunshine_der(pem.data, pem.length, &der));
    CHECK(sheprdr_sunshine_certificate_signature(der.data, der.length, &signature));
    CHECK(signature.length == 256);
    CHECK(!sheprdr_sunshine_sign(pkcs12.data, pkcs12.length, "wrong test passphrase",
                                 challenge, sizeof(challenge), &proof));
    CHECK(sheprdr_sunshine_sign(pkcs12.data, pkcs12.length, password,
                                challenge, sizeof(challenge), &proof));
    CHECK(sheprdr_sunshine_verify(der.data, der.length, challenge, sizeof(challenge),
                                  proof.data, proof.length));
    proof.data[3] ^= 0xff;
    CHECK(!sheprdr_sunshine_verify(der.data, der.length, challenge, sizeof(challenge),
                                   proof.data, proof.length));
    sheprdr_sunshine_bytes_free(&signature);
    sheprdr_sunshine_bytes_free(&proof);
    sheprdr_sunshine_bytes_free(&der);
    sheprdr_sunshine_bytes_free(&pem);
    sheprdr_sunshine_bytes_free(&pkcs12);
}

int main(void) {
    test_aes128_ecb_matches_external_test_vector();
    test_client_identity_round_trips_and_signs_the_challenge();
    return 0;
}
