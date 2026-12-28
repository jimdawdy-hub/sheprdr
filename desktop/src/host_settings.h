#pragma once
#include <QRegularExpression>

inline bool validUploadDirectory(const QString &directory) {
    static const QRegularExpression path(R"(^~?/(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+/?\z)");
    auto parts = directory.split('/');
    return directory.size() < 4096 && path.match(directory).hasMatch() &&
           !parts.contains(".") && !parts.contains("..");
}

inline QByteArray wakeAddress(const QString &mac) {
    static const QRegularExpression address(R"(^[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\1){4}[0-9A-Fa-f]{2}\z)");
    if (!address.match(mac).hasMatch()) return {};
    auto bytes = QByteArray::fromHex(mac.toLatin1());
    if ((bytes.front() & 1) || bytes == QByteArray(6, 0)) return {};
    return bytes;
}
