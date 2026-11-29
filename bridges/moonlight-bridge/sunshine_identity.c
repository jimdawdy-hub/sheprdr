#include "sheprdr_sunshine.h"

#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/rand.h>
#include <openssl/rsa.h>
#include <string.h>

enum { max_blob = 64 * 1024, block_size = 16 };

void sheprdr_sunshine_bytes_free(SheprdrBytes *bytes) {
    OPENSSL_clear_free(bytes->data, bytes->length);
    bytes->data = NULL;
    bytes->length = 0;
}

static bool copy_bytes(const unsigned char *data, size_t size, SheprdrBytes *bytes) {
    if (data == NULL || size == 0 || size > max_blob) return false;
    unsigned char *copy = OPENSSL_memdup(data, size);
    if (copy == NULL) return false;
    *bytes = (SheprdrBytes){.data = copy, .length = size};
    return true;
}

static bool create_certificate(X509 *certificate, EVP_PKEY *key) {
    uint8_t serial_bytes[8];
    if (RAND_bytes(serial_bytes, sizeof(serial_bytes)) != 1) return false;
    uint64_t serial;
    memcpy(&serial, serial_bytes, sizeof(serial));
    serial &= INT64_MAX;
    X509_NAME *subject = X509_get_subject_name(certificate);
    return subject != NULL && X509_set_version(certificate, 2) == 1 &&
        ASN1_INTEGER_set_uint64(X509_get_serialNumber(certificate), serial == 0 ? 1 : serial) == 1 &&
        X509_gmtime_adj(X509_getm_notBefore(certificate), -300) != NULL &&
        X509_gmtime_adj(X509_getm_notAfter(certificate), 157680000L) != NULL &&
        X509_set_pubkey(certificate, key) == 1 &&
        X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_ASC,
                                   (const unsigned char *)"Sheprdr", -1, -1, 0) == 1 &&
        X509_set_issuer_name(certificate, subject) == 1 &&
        X509_sign(certificate, key, EVP_sha256()) > 0;
}

bool sheprdr_sunshine_identity(const char *password, SheprdrBytes *pkcs12, SheprdrBytes *pem) {
    EVP_PKEY *key = EVP_RSA_gen(2048);
    X509 *certificate = X509_new();
    BIO *pem_buffer = BIO_new(BIO_s_mem());
    PKCS12 *container = NULL;
    bool ok = false;
    if (key != NULL && certificate != NULL && pem_buffer != NULL &&
        create_certificate(certificate, key) && PEM_write_bio_X509(pem_buffer, certificate) == 1) {
        container = PKCS12_create(password, "Sheprdr Sunshine Client", key, certificate, NULL, 0, 0, 0, 0, 0);
        if (container != NULL) {
            unsigned char *binary = NULL;
            const int binary_length = i2d_PKCS12(container, &binary);
            char *text = NULL;
            const long text_length = BIO_get_mem_data(pem_buffer, &text);
            if (binary_length > 0 && text_length > 0 && copy_bytes((unsigned char *)text, (size_t)text_length, pem)) {
                *pkcs12 = (SheprdrBytes){.data = binary, .length = (size_t)binary_length};
                ok = true;
            } else {
                OPENSSL_clear_free(binary, binary_length > 0 ? (size_t)binary_length : 0);
            }
        }
    }
    PKCS12_free(container);
    BIO_free(pem_buffer);
    X509_free(certificate);
    EVP_PKEY_free(key);
    return ok;
}

static PKCS12 *read_pkcs12(const uint8_t *pkcs12, size_t length) {
    if (pkcs12 == NULL || length == 0 || length > max_blob) return NULL;
    const uint8_t *cursor = pkcs12;
    PKCS12 *container = d2i_PKCS12(NULL, &cursor, (long)length);
    if (cursor != pkcs12 + length) {
        PKCS12_free(container);
        return NULL;
    }
    return container;
}

bool sheprdr_sunshine_macos14_pkcs12(const uint8_t *pkcs12, size_t length, const char *password,
                                    SheprdrBytes *compatible) {
    PKCS12 *container = read_pkcs12(pkcs12, length);
    if (container == NULL) return false;

    EVP_PKEY *key = NULL;
    X509 *certificate = NULL;
    PKCS12 *temporary = NULL;
    unsigned char *output = NULL;
    int size = 0;
    if (PKCS12_parse(container, password, &key, &certificate, NULL) == 1 &&
        key != NULL && certificate != NULL) {
        const int pbe = NID_pbe_WithSHA1And3_Key_TripleDES_CBC;
        temporary = PKCS12_create(password, "Sheprdr Sunshine Client", key, certificate, NULL,
                                  pbe, pbe, PKCS12_DEFAULT_ITER, -1, 0);
        if (temporary != NULL &&
            PKCS12_set_mac(temporary, password, -1, NULL, 0, PKCS12_DEFAULT_ITER, EVP_sha1()) == 1) {
            size = i2d_PKCS12(temporary, &output);
        }
    }
    PKCS12_free(temporary);
    X509_free(certificate);
    EVP_PKEY_free(key);
    PKCS12_free(container);
    if (size <= 0) {
        OPENSSL_clear_free(output, 0);
        return false;
    }
    *compatible = (SheprdrBytes){.data = output, .length = (size_t)size};
    return true;
}

static X509 *read_der(const uint8_t *der, size_t length) {
    if (der == NULL || length == 0 || length > max_blob) return NULL;
    const uint8_t *cursor = der;
    X509 *certificate = d2i_X509(NULL, &cursor, (long)length);
    if (cursor != der + length) {
        X509_free(certificate);
        return NULL;
    }
    return certificate;
}

bool sheprdr_sunshine_der(const uint8_t *pem, size_t length, SheprdrBytes *der) {
    if (pem == NULL || length == 0 || length > max_blob) return false;
    BIO *input = BIO_new_mem_buf(pem, (int)length);
    if (input == NULL) return false;
    X509 *certificate = PEM_read_bio_X509(input, NULL, NULL, NULL);
    BIO_free(input);
    if (certificate == NULL) return false;
    unsigned char *output = NULL;
    const int size = i2d_X509(certificate, &output);
    X509_free(certificate);
    if (size <= 0) {
        OPENSSL_free(output);
        return false;
    }
    *der = (SheprdrBytes){.data = output, .length = (size_t)size};
    return true;
}

bool sheprdr_sunshine_certificate_signature(const uint8_t *der, size_t length, SheprdrBytes *signature) {
    X509 *certificate = read_der(der, length);
    if (certificate == NULL) return false;
    const ASN1_BIT_STRING *value = NULL;
    X509_get0_signature(&value, NULL, certificate);
    const int size = value == NULL ? 0 : ASN1_STRING_length(value);
    const bool ok = size > 0 && copy_bytes(ASN1_STRING_get0_data(value), (size_t)size, signature);
    X509_free(certificate);
    return ok;
}

bool sheprdr_sunshine_sign(const uint8_t *pkcs12, size_t length, const char *password,
                           const uint8_t *message, size_t message_length, SheprdrBytes *proof) {
    if (message_length > max_blob) return false;
    PKCS12 *container = read_pkcs12(pkcs12, length);
    EVP_PKEY *key = NULL;
    EVP_MD_CTX *context = EVP_MD_CTX_new();
    bool ok = false;
    if (container != NULL && context != NULL &&
        PKCS12_parse(container, password, &key, NULL, NULL) == 1 &&
        EVP_DigestSignInit(context, NULL, EVP_sha256(), NULL, key) == 1) {
        size_t size = 0;
        if (EVP_DigestSign(context, NULL, &size, message, message_length) == 1 &&
            size != 0 && size <= max_blob) {
            const size_t allocation = size;
            unsigned char *signature = OPENSSL_malloc(allocation);
            if (signature != NULL && EVP_DigestSign(context, signature, &size, message, message_length) == 1) {
                *proof = (SheprdrBytes){.data = signature, .length = size};
                ok = true;
            } else {
                OPENSSL_clear_free(signature, allocation);
            }
        }
    }
    EVP_MD_CTX_free(context);
    EVP_PKEY_free(key);
    PKCS12_free(container);
    return ok;
}

bool sheprdr_sunshine_verify(const uint8_t *der, size_t length, const uint8_t *message,
                             size_t message_length, const uint8_t *proof, size_t proof_length) {
    if (message_length > max_blob || proof_length == 0 || proof_length > max_blob) return false;
    X509 *certificate = read_der(der, length);
    if (certificate == NULL) return false;
    EVP_PKEY *key = X509_get_pubkey(certificate);
    EVP_MD_CTX *context = EVP_MD_CTX_new();
    const bool ok = key != NULL && context != NULL &&
        EVP_DigestVerifyInit(context, NULL, EVP_sha256(), NULL, key) == 1 &&
        EVP_DigestVerify(context, proof, proof_length, message, message_length) == 1;
    EVP_MD_CTX_free(context);
    EVP_PKEY_free(key);
    X509_free(certificate);
    return ok;
}

bool sheprdr_sunshine_aes128(const uint8_t key[16], const uint8_t *input, size_t length, uint8_t *output,
                             bool encrypt) {
    if (length == 0 || length > max_blob || length % block_size != 0) return false;
    EVP_CIPHER_CTX *context = EVP_CIPHER_CTX_new();
    if (context == NULL) return false;
    int produced = 0, tail = 0;
    uint8_t final_block[block_size];
    const bool ok = EVP_CipherInit_ex(context, EVP_aes_128_ecb(), NULL, key, NULL, encrypt) == 1 &&
        EVP_CIPHER_CTX_set_padding(context, 0) == 1 &&
        EVP_CipherUpdate(context, output, &produced, input, (int)length) == 1 &&
        produced == (int)length && EVP_CipherFinal_ex(context, final_block, &tail) == 1 && tail == 0;
    EVP_CIPHER_CTX_free(context);
    OPENSSL_cleanse(final_block, sizeof(final_block));
    return ok;
}
