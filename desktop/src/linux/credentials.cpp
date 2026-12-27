#include <libsecret/secret.h>
#include "credentials.h"

namespace {
const SecretSchema schema = {
    "org.sheprdr.Desktop", SECRET_SCHEMA_NONE, {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING}}
};

struct Operation {
    GCancellable *cancel = g_cancellable_new();
    GError *error = nullptr;
    ~Operation() {
        g_clear_error(&error);
        g_object_unref(cancel);
    }
};

class Keyring final : public CredentialStore {
    QByteArray read(const QString &name, std::stop_token stop) override {
        Operation op;
        std::stop_callback cancel(stop, [&] { g_cancellable_cancel(op.cancel); });
        auto raw = secret_password_lookup_sync(&schema, op.cancel, &op.error,
                                               "account", name.toUtf8().constData(), nullptr);
        if (op.error) throw QString("Could not read the system keyring. Check that it is unlocked.");
        if (!raw) {
            // A dismissed unlock can also return NULL without an error.
            auto matches = secret_password_search_sync(&schema, SECRET_SEARCH_ALL, op.cancel, &op.error,
                                                        "account", name.toUtf8().constData(), nullptr);
            if (!matches && !op.error) return {};
            g_list_free_full(matches, g_object_unref);
            throw QString("Cannot read a saved entry. Unlock the system keyring and retry.");
        }
        auto value = QByteArray::fromBase64Encoding(QByteArray(raw), QByteArray::AbortOnBase64DecodingErrors);
        secret_password_free(raw);
        if (!value || value.decoded.isEmpty()) throw QString("Invalid entry in the system keyring.");
        return value.decoded;
    }

    void write(const QString &name, const QByteArray &value, std::stop_token stop) override {
        Operation op;
        std::stop_callback cancel(stop, [&] { g_cancellable_cancel(op.cancel); });
        if (!secret_password_store_sync(&schema, SECRET_COLLECTION_DEFAULT, "Sheprdr",
                                        value.toBase64().constData(), op.cancel, &op.error,
                                        "account", name.toUtf8().constData(), nullptr))
            throw QString("Could not save to the system keyring.");
    }
};
}

std::unique_ptr<CredentialStore> systemCredentials() {
    return std::make_unique<Keyring>();
}
