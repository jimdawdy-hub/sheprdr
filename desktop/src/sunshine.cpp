#include "sunshine.h"
#include "sunshine_http.h"
#include "session.h"
#include <QCryptographicHash>
#include <QRandomGenerator>
#include <QtEndian>
#include <openssl/rand.h>
#include <sheprdr_moonlight.h>
extern "C" {
#include <sheprdr_sunshine.h>
}
#include <QSet>
#include <QUrl>
#include <QXmlStreamReader>

namespace {
constexpr int maxReply = 256 * 1024;
const QString invalid = "Invalid response from Sunshine.";
struct Unpaired : QString {
    Unpaired() : QString("Sunshine no longer recognizes this client.") {}
};

struct Element {
    QString name, text;
    QList<Element> children;

    QString value(const QString &key, bool optional = false) const {
        QString answer;
        bool found = false;
        for (const auto &child : children) {
            if (child.name != key) continue;
            if (found || !child.children.isEmpty()) throw invalid;
            found = true;
            answer = child.text.trimmed();
        }
        if (!optional && answer.isEmpty()) throw invalid;
        return answer;
    }
};

Element parse(const QByteArray &data) {
    if (data.size() > maxReply) throw invalid;
    QXmlStreamReader xml(data);
    QList<Element> stack;
    Element root;
    int count = 0;
    while (!xml.atEnd()) {
        xml.readNext();
        if (xml.isDTD()) throw invalid;
        if (xml.isStartElement()) {
            if (++count > 2048 || stack.size() >= 16) throw invalid;
            if (stack.empty()) {
                if (xml.name() != u"root") throw invalid;
                const auto attributes = xml.attributes();
                const auto status = attributes.value(u"status_code");
                if (status == u"401") throw Unpaired();
                if (status != u"200") throw invalid;
            }
            stack.append(Element{xml.name().toString(), {}, {}});
        } else if (xml.isCharacters() && !stack.empty()) {
            stack.last().text += xml.text();
        } else if (xml.isEndElement()) {
            auto node = stack.takeLast();
            if (stack.empty()) root = std::move(node);
            else stack.last().children.append(std::move(node));
        }
    }
    if (xml.hasError() || root.name.isEmpty()) throw invalid;
    return root;
}

int number(const QString &text) {
    bool ok;
    auto n = text.toInt(&ok);
    if (!ok || n < 0) throw invalid;
    return n;
}

QByteArray version(const QString &text) {
    auto parts = text.split('.');
    if (parts.size() != 4) throw invalid;
    for (int i = 0; i < 4; ++i) {
        if (i == 3 && parts[i] == "-1") continue;
        if (number(parts[i]) > 65535) throw invalid;
    }
    return text.toLatin1();
}
}

ServerInfo serverInfo(const QByteArray &data) {
    auto root = parse(data);
    auto status = root.value("PairStatus");
    auto port = root.value("HttpsPort", true);
    auto modes = root.value("ServerCodecModeSupport", true);
    auto gfe = root.value("GfeVersion", true);
    ServerInfo info;
    info.id = root.value("uniqueid").toUtf8();
    info.appVersion = version(root.value("appversion"));
    if (!gfe.isEmpty()) info.gfeVersion = version(gfe);
    auto https = port.isEmpty() || port == "0" ? 47984 : number(port);
    if (!https || https > 65535 || info.id.size() > 128 || (status != "0" && status != "1")) throw invalid;
    info.port = https;
    info.codecs = modes.isEmpty() ? 0 : number(modes);
    info.paired = status == "1";
    info.active = number(root.value("currentgame"));
    const auto state = root.value("state");
    info.busy = state.endsWith("_SERVER_BUSY");
    if (!info.busy && !state.endsWith("_SERVER_FREE")) throw invalid;
    return info;
}

QByteArray ServerInfo::action(int app, const QByteArray &expectedId) const {
    if (id != expectedId) throw QString("Sunshine identity changed. Connection blocked.");
    if (!paired) throw Unpaired();
    if (active == app) return "resume";
    if (active || busy) throw QString("Sunshine is running a different application.");
    return "launch";
}

int applicationId(const QByteArray &data, const QString &name) {
    QSet<int> ids;
    int match = 0;
    const auto root = parse(data);
    for (const auto &entry : root.children) {
        if (entry.name != "App") continue;
        auto id = number(entry.value("ID"));
        if (!id || ids.contains(id)) throw invalid;
        ids.insert(id);
        if (entry.value("AppTitle") == name) {
            if (match) throw invalid;
            match = id;
        }
    }
    if (!match) throw QString("Sunshine does not offer the requested application.");
    return match;
}

QByteArray streamUrl(const QString &input, const QString &host) {
    QUrl url(input, QUrl::StrictMode);
    if (!url.isValid() || (url.scheme() != "rtsp" && url.scheme() != "rtspenc") ||
        url.host().isEmpty() || url.port() < 1 || url.authority().contains('@') || url.hasFragment())
        throw invalid;
    url.setHost(host);
    if (!url.isValid()) throw invalid;
    return url.toEncoded();
}

namespace {
struct Bytes : SheprdrBytes {
    Bytes() : SheprdrBytes{} {}
    ~Bytes() { sheprdr_sunshine_bytes_free(this); }
    Bytes(const Bytes &) = delete;
    QByteArray copy() const { return QByteArray(reinterpret_cast<char *>(data), length); }
};

const uint8_t *bytes(const QByteArray &data) {
    return reinterpret_cast<const uint8_t *>(data.constData());
}

QByteArray randomBytes(int length) {
    QByteArray data(length, Qt::Uninitialized);
    if (RAND_bytes(reinterpret_cast<uint8_t *>(data.data()), length) != 1)
        throw QString("Secure random data unavailable.");
    return data;
}

QByteArray sha256(const QByteArray &data) {
    return QCryptographicHash::hash(data, QCryptographicHash::Sha256);
}

QByteArray hex(const QString &text) {
    auto data = QByteArray::fromHex(text.toLatin1());
    if (data.isEmpty() || data.toHex() != text.toLower().toLatin1()) throw invalid;
    return data;
}

QByteArray signature(const QByteArray &der) {
    Bytes output;
    if (!sheprdr_sunshine_certificate_signature(bytes(der), der.size(), &output)) throw invalid;
    return output.copy();
}

QByteArray cryptBlock(const QByteArray &key, const QByteArray &data, bool encrypt) {
    QByteArray out(data.size(), Qt::Uninitialized);
    if (!sheprdr_sunshine_aes128(bytes(key), bytes(data), data.size(),
                                 reinterpret_cast<uint8_t *>(out.data()), encrypt)) throw invalid;
    return out;
}

Element pairRequest(const SunshineHttp &http, const QByteArray &args, int timeout = 5) {
    auto response = parse(http.get("pair", "&devicename=Sheprdr&updateState=1&" + args, timeout));
    if (response.value("paired") != "1") throw QString("Sunshine rejected the PIN.");
    return response;
}

ServerInfo checkedInfo(const SunshineHttp &tls) {
    auto info = serverInfo(tls.get("serverinfo"));
    if (info.id != tls.pairing.serverId) throw QString("Sunshine identity changed. Connection blocked.");
    if (!info.paired) throw Unpaired();
    return info;
}

QByteArray verifyPin(const SunshineHttp &http, const QByteArray &pin, Pairing &p) {
    Bytes bundle, cert;
    p.clientId = randomBytes(8).toHex();
    p.password = randomBytes(24).toHex();
    if (!sheprdr_sunshine_identity(p.password.constData(), &bundle, &cert))
        throw QString("Cannot create a Sunshine identity.");
    p.bundle = bundle.copy();
    p.loadClient();
    const auto discovery = serverInfo(http.get("serverinfo"));
    p.port = discovery.port;
    p.serverId = discovery.id;
    const auto salt = randomBytes(16);
    const auto key = sha256(salt + pin).left(16);
    const auto reply = pairRequest(http, "phrase=getservercert&salt=" + salt.toHex() +
                                   "&clientcert=" + cert.copy().toHex(), 120);
    p.certificate = QSslCertificate(hex(reply.value("plaincert"))).toDer();
    if (p.certificate.isEmpty()) throw invalid;

    const auto challenge = randomBytes(16);
    auto answer = pairRequest(http, "clientchallenge=" + cryptBlock(key, challenge, true).toHex());
    auto response = cryptBlock(key, hex(answer.value("challengeresponse")), false);
    if (response.size() < 48) throw invalid;
    const auto secret = randomBytes(16);
    auto proof = sha256(response.mid(32, 16) + signature(p.client.toDer()) + secret);
    auto signedReply = pairRequest(http, "serverchallengeresp=" + cryptBlock(key, proof, true).toHex());
    auto data = hex(signedReply.value("pairingsecret"));
    if (data.size() <= 16 ||
        !sheprdr_sunshine_verify(bytes(p.certificate), p.certificate.size(), bytes(data), 16,
                                 bytes(data) + 16, data.size() - 16))
        throw QString("Cannot verify the Sunshine server identity.");
    if (sha256(challenge + signature(p.certificate) + data.left(16)) != response.left(32))
        throw QString("Sunshine PIN did not match.");

    Bytes signedSecret;
    if (!sheprdr_sunshine_sign(bytes(p.bundle), p.bundle.size(), p.password.constData(),
                               bytes(secret), secret.size(), &signedSecret)) throw invalid;
    return secret + signedSecret.copy();
}
}

Stream Session::prepareStream() {
    const auto token = stop.get_token();
    const auto name = QString("sunshine/%1/%2").arg(profile.host.toLower()).arg(profile.port);
    const auto saved = store.read(name, token);
    auto retry = automatic ? &transient : nullptr;
    Pairing p;
    ServerInfo info;
    if (!saved.isNull()) {
        p = Pairing::decode(saved);
        SunshineHttp pinned{profile.host, p.port, p, token, true, retry};
        try {
            info = checkedInfo(pinned);
        } catch (const Unpaired &error) {
            ask(error, "Pair again");
        }
    }
    if (!info.paired) {
        if (automatic) throw QString("Pairing required. Click Reconnect.");
        const auto oldId = p.serverId;
        const auto oldCertificate = p.certificate;
        p = Pairing();
        const auto pin = QByteArray::number(QRandomGenerator::system()->bounded(10000)).rightJustified(4, '0');
        emit status("Enter PIN " + pin + " in Sunshine on " + profile.host + ".");
        SunshineHttp plain{profile.host, profile.port, p, token, false};
        auto proof = verifyPin(plain, pin, p);
        if (!saved.isNull() && (oldId != p.serverId || oldCertificate != p.certificate))
            throw QString("Sunshine identity changed. Connection blocked.");
        trust(sha256(p.certificate));
        pairRequest(plain, "clientpairingsecret=" + proof.toHex());
        SunshineHttp paired{profile.host, p.port, p, token, true};
        pairRequest(paired, "phrase=pairchallenge");
        info = checkedInfo(paired);
        store.write(name, p.encode(), token);
    }
    SunshineHttp tls{profile.host, p.port, p, token, true, retry};
    const int app = applicationId(tls.get("applist"), profile.app);
    const auto endpoint = info.action(app, p.serverId);
    const auto key = randomBytes(16);
    const auto iv = randomBytes(4) + QByteArray(12, 0);
    const auto mode = QByteArray::number(profile.size.width()) + "x" +
                      QByteArray::number(profile.size.height()) + "x" + QByteArray::number(profile.fps);
    const auto args = "&appid=" + QByteArray::number(app) + "&mode=" + mode +
        "&additionalStates=1&sops=0&rikey=" + key.toHex() +
        "&rikeyid=" + QByteArray::number(qFromBigEndian<qint32>(iv.constData())) +
        "&localAudioPlayMode=0&surroundAudioInfo=196610&remoteControllersBitmap=0&gcmap=0&gcpersist=0" +
        sheprdr_moonlight_launch_parameters();
    info = serverInfo(tls.get("serverinfo"));
    if (info.action(app, p.serverId) != endpoint) throw QString("Sunshine changed applications. Try again.");
    auto reply = parse(tls.get(endpoint, args, 20));
    return {info, streamUrl(reply.value("sessionUrl0"), profile.host), key, iv};
}
