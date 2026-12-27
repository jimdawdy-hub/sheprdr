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
            p.label = field(tile, "label");
            p.host = field(tile, "host");
            static const QRegularExpression dns(R"(^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*\.?\z)");
            if (p.host.size() > 253 || (!dns.match(p.host).hasMatch() && QHostAddress(p.host).isNull()))
                throw QString("Expected a DNS name or IP address.");
            p.size = QSize(number(tile, "width", 8192), number(tile, "height", 8192));
            if (kind == "moonlight") {
                if (field(tile, "codec") != "h264") throw QString("Sunshine requires H.264.");
                p.port = 47989;
                p.app = field(tile, "app");
                p.fps = number(tile, "fps", 65535);
                result << p;
                continue;
            }
            p.port = number(tile, "port", 65535);
            p.username = field(tile, "username", true);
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
