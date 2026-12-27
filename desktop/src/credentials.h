#pragma once
#include <QString>
#include <stop_token>
#include <memory>

struct CredentialStore {
    virtual ~CredentialStore() = default;
    // A null result means no entry. Keyring failures must stop the connection.
    virtual QByteArray read(const QString &name, std::stop_token stop) = 0;
    virtual void write(const QString &name, const QByteArray &value, std::stop_token stop) = 0;
};

std::unique_ptr<CredentialStore> systemCredentials();
