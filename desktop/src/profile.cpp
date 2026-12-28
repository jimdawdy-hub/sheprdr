#include "profile.h"
#include <QHostAddress>
#include <QRegularExpression>
#include <QSet>
#include <toml.hpp>

namespace {
QString field(const toml::table &tile, std::string_view name, bool optional = false) {
    if (optional && !tile.contains(name)) return {};
    auto text = QString::fromStdString(tile[name].value_or(std::string{}));
    if (text.trimmed().isEmpty() || text.contains(QChar::Null))
        throw QString("Missing or invalid tile field %1.").arg(QString::fromUtf8(name.data(), name.size()));
    return text;
}

int number(const toml::table &tile, std::string_view name, int limit) {
    const auto value = tile[name].value_exact<int64_t>().value_or(0);
    if (value < 1 || value > limit)
        throw QString("Invalid tile field %1.").arg(QString::fromUtf8(name.data(), name.size()));
    return int(value);
}

bool validHost(QString host) {
    if (host.contains(':'))
        return !host.contains('%') && host.trimmed() == host &&
               QHostAddress(host).protocol() == QAbstractSocket::IPv6Protocol;
    if (host.endsWith('.')) host.chop(1);
    if (host.size() > 253) return false;
    static const QRegularExpression label(R"(^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z)");
    for (const auto &part : host.split('.'))
        if (!label.match(part).hasMatch()) return false;
    return true;
}
}

QList<Profile> profiles(const QByteArray &text) {
    toml::table config;
    try {
        config = toml::parse(std::string_view(text.constData(), text.size()));
    } catch (const toml::parse_error &error) {
        throw QString("Invalid TOML on line %1.").arg(error.source().begin.line);
    }
    QList<Profile> result;
    QSet<QString> ids;
    if (auto tiles = config["tiles"].as_array()) {
        for (const auto &entry : *tiles) {
            if (!entry.is_table()) throw QString("Expected [[tiles]] in the workspace.");
            const auto &tile = *entry.as_table();
            const auto kind = field(tile, "kind");
            if (kind != "rdp" && kind != "moonlight") continue;
            if (tile.contains("password")) throw QString("Remove passwords from config.toml.");
            Profile p;
            p.id = field(tile, "id");
            if (ids.contains(p.id)) throw QString("Duplicate tile id.");
            ids.insert(p.id);
            const auto reconnect = tile.contains("auto_reconnect")
                ? tile["auto_reconnect"] : std::as_const(config)["window"]["auto_reconnect"];
            if (reconnect && !reconnect.is_boolean()) throw QString("Expected boolean auto_reconnect.");
            p.autoReconnect = reconnect.value_or(true);
            p.label = field(tile, "label");
            p.host = field(tile, "host");
            if (!validHost(p.host)) throw QString("Expected a DNS name or IP address.");
            p.size = QSize(number(tile, "width", 8192), number(tile, "height", 8192));
            if (kind == "moonlight") {
                if (tile.contains("port") || tile.contains("username") || tile.contains("certificate_sha256"))
                    throw QString("Moonlight tiles cannot use port, username or certificate_sha256.");
                if (field(tile, "codec") != "h264") throw QString("Sunshine requires H.264.");
                p.port = 47989;
                p.app = field(tile, "app");
                p.fps = number(tile, "fps", 65535);
                result << p;
                continue;
            }
            if (tile.contains("app") || tile.contains("codec") || tile.contains("fps"))
                throw QString("RDP tiles cannot use app, codec or fps.");
            p.port = number(tile, "port", 65535);
            p.username = field(tile, "username", true);
            static const QRegularExpression control(R"([\p{Cc}\p{Cf}])");
            if (p.username.toUtf8().size() > 255 || control.match(p.username).hasMatch())
                throw QString("Invalid RDP username.");
            const auto pin = field(tile, "certificate_sha256", true);
            static const QRegularExpression fingerprint(
                R"(^([a-fA-F0-9]{64}|([a-fA-F0-9]{2}:){31}[a-fA-F0-9]{2})\z)");
            if (!pin.isEmpty() && !fingerprint.match(pin).hasMatch())
                throw QString("Invalid SHA-256 certificate fingerprint.");
            p.pin = pin.toLower().remove(':').toLatin1();
            result << p;
        }
    }
    if (result.isEmpty()) throw QString("No supported desktops in config.toml.");
    return result;
}
