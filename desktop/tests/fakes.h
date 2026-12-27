#pragma once

#include "credentials.h"
#include <QHash>
#include <QMutex>
#include <QProcess>
#include <QSslCertificate>
#include <QSslKey>

struct MemoryStore : CredentialStore {
    QHash<QString, QByteArray> values;
    QMutex mutex;
    QByteArray read(const QString &name, std::stop_token) override {
        QMutexLocker lock(&mutex);
        return values.value(name);
    }
    void write(const QString &name, const QByteArray &value, std::stop_token) override {
        QMutexLocker lock(&mutex);
        values.insert(name, value);
    }
};

struct TestIdentity {
    QSslCertificate cert;
    QSslKey key;

    TestIdentity() {
        QProcess openssl;
        openssl.start("openssl", {"req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                                  "-subj", "/CN=guest", "-keyout", "-", "-out", "-"});
        if (!openssl.waitForFinished(10000) || openssl.exitCode()) qFatal("Cannot create test certificate");
        auto pem = openssl.readAllStandardOutput();
        cert = QSslCertificate(pem);
        key = QSslKey(pem, QSsl::Rsa);
        if (cert.isNull() || key.isNull()) qFatal("Cannot read test certificate");
    }
    QByteArray pin() const { return cert.digest(QCryptographicHash::Sha256).toHex(); }
};
