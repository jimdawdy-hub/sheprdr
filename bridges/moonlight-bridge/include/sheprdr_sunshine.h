#ifndef SHEPRDR_SUNSHINE_H
#define SHEPRDR_SUNSHINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t *data;
    size_t length;
} SheprdrBytes;

void sheprdr_sunshine_bytes_free(SheprdrBytes *bytes);
bool sheprdr_sunshine_identity(const char *password, SheprdrBytes *pkcs12, SheprdrBytes *pem);
/* Temporary PKCS#12 representation for macOS 14 import. Clear it after use. */
bool sheprdr_sunshine_macos14_pkcs12(const uint8_t *pkcs12, size_t length, const char *password,
                                    SheprdrBytes *compatible);
bool sheprdr_sunshine_der(const uint8_t *pem, size_t length, SheprdrBytes *der);
bool sheprdr_sunshine_certificate_signature(const uint8_t *der, size_t length, SheprdrBytes *signature);
bool sheprdr_sunshine_sign(const uint8_t *pkcs12, size_t length, const char *password,
                           const uint8_t *message, size_t message_length, SheprdrBytes *proof);
bool sheprdr_sunshine_verify(const uint8_t *der, size_t length, const uint8_t *message,
                             size_t message_length, const uint8_t *proof, size_t proof_length);
bool sheprdr_sunshine_aes128(const uint8_t key[16], const uint8_t *input, size_t length, uint8_t *output,
                             bool encrypt);

#endif
