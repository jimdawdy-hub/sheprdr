#include "clipboard.h"
#include "session.h"
#include <QApplication>
#include <QClipboard>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QTimer>
#include <optional>

namespace {
class SunshineClipboard final : public Clipboard {
    QClipboard *board = QApplication::clipboard();
    QProcess helper;
    QTimer timeout;
    qint64 revision = 1, sampled = 1;
    bool connected = false, armed = false;
    struct Push {
        Action action;
        qint64 revision;
        bool cancelled = false;
    };
    std::optional<Push> push;

public:
    SunshineClipboard(const Profile &p, Session &s, QPushButton &b) : Clipboard(p, s, b) {
        status("No clipboard", false);
        if (profile.sshTarget.isEmpty()) return;
        connect(board, &QClipboard::dataChanged, this, [this] {
            if (repeatedSelection()) return;
            ++revision;
            if (!automatic()) sampled = revision;
        });
        connect(&helper, &QProcess::readyReadStandardOutput, this, [this] {
            while (helper.canReadLine()) {
                auto line = helper.readLine(6 * profile.maxBytes + 4096);
                if (!line.endsWith('\n')) return stop();
                handle(QJsonDocument::fromJson(line).object());
            }
            if (helper.bytesAvailable() > 6 * profile.maxBytes + 4096) stop();
        });
        connect(&helper, &QProcess::errorOccurred, this, [this] { stop(); });
        connect(&helper, &QProcess::finished, this, [this] { stop(); });
        timeout.setSingleShot(true);
        connect(&timeout, &QTimer::timeout, this, [this] { stop(); });
        helper.setStandardErrorFile(QProcess::nullDevice());
        helper.start(QCoreApplication::applicationDirPath() + "/cliphub-desktop",
                     {"--mode", profile.clipboardMode, "--max-bytes", QString::number(profile.maxBytes),
                      "--id", profile.id, "--target", profile.sshTarget, "--kind", profile.sessionType,
                      "--session", profile.clipboardSession});
    }

    ~SunshineClipboard() override {
        helper.disconnect(this);
        helper.closeWriteChannel();
        if (helper.state() != QProcess::NotRunning && !helper.waitForFinished(150)) {
            helper.kill();
            helper.waitForFinished(150);
        }
    }

    void focus(bool active) override {
        if (active == selected) return;
        selected = active;
        if (!active && push && push->action != Copy) push->cancelled = true;
        if (profile.clipboardMode != "focused" || profile.sshTarget.isEmpty()) return;
        sampled = revision;
        armed = false;
        write({{"kind", "focus"}, {"target", active ? profile.id : QString{}}});
    }

    void broadcast(bool active, bool recipient) override {
        if (push) push->cancelled = true;
        sampled = revision;
        paused = active;
        focus(recipient);
    }

    void send(Action action) override {
        if (push || (action != Copy && !selected)) return;
        if (profile.sshTarget.isEmpty() && action != Copy) {
            auto mime = board->mimeData();
            auto text = allowed(mime, true) ? plain(mime) : QString{};
            if (text.isEmpty()) return status("No usable text", false);
            Input request{Input::Text};
            request.text = text.toUtf8();
            session.send(std::move(request));
            return status("Typing requested", false);
        }
        if (!connected) return;
        push = Push{action, revision};
        status("Sending…", false);
        timeout.start(5000);
        write({{"kind", "send_at"}, {"target", profile.id}, {"revision", revision}});
    }

private:
    void stop() {
        connected = armed = false;
        push.reset();
        timeout.stop();
        status("No clipboard", false);
        if (helper.state() != QProcess::NotRunning) helper.kill();
    }

    void write(QJsonObject message) {
        if (helper.state() == QProcess::NotRunning) return;
        auto line = QJsonDocument(message).toJson(QJsonDocument::Compact) + '\n';
        if (helper.bytesToWrite() > 6 * profile.maxBytes + 4096 ||
            helper.write(line) != line.size()) stop();
    }

    void sample(qint64 id, bool manual) {
        // The Go host reads its baseline before reporting the new focus
        // lease. Keep that baseline at the selection from focus time. A
        // copy made during the handshake belongs to the first armed poll.
        if (!manual && connected && profile.clipboardMode == "focused" && selected && !armed) {
            write({{"kind", "sample"}, {"id", id}, {"revision", sampled}, {"text", QString{}}});
            return;
        }
        auto before = revision;
        QString text;
        if ((manual && push && !push->cancelled && push->revision == before) ||
            (!manual && sampled != before && automatic() && connected)) {
            auto mime = board->mimeData();
            if (allowed(mime, manual)) text = plain(mime);
        }
        if (revision != before) text.clear();
        if (!manual) sampled = before;
        write({{"kind", "sample"}, {"id", id}, {"revision", before}, {"text", text}});
    }

    void apply(qint64 id, qint64 expected, const QString &text) {
        bool valid = receives() && connected && (armed || profile.clipboardMode == "shared") &&
                     revision == expected && !text.isEmpty() && !text.contains(QChar::Null) &&
                     text.toUtf8().size() <= profile.maxBytes;
        if (valid) {
            board->setText(text);
            sampled = revision;
        }
        write({{"kind", "written"}, {"id", id}, {"revision", revision}, {"applied", valid}});
    }

    void keys(bool terminal) {
        // Shift+Insert or Ctrl+Shift+V, submitted to this connection only.
        auto key = [this](int code, bool down) { session.send({Input::Key, code, down}); };
        if (terminal) key(0xa2, true);
        key(0xa0, true);
        key(terminal ? 'V' : 0x12d, true);
        key(terminal ? 'V' : 0x12d, false);
        key(0xa0, false);
        if (terminal) key(0xa2, false);
    }

    void handle(const QJsonObject &message) {
        auto state = message.value("state").toString();
        auto copy = message.value("revision").toInteger(-1);
        auto id = message.value("id").toInteger();
        if (state == "read") return sample(id, message.value("explicit").toBool());
        if (state == "write") return apply(id, copy, message.value("text").toString());
        if (message.value("target").toString() != profile.id) return;
        if (state == "connected" || state == "focused") {
            if (!connected) sampled = revision;
            connected = true;
            armed = state == "focused";
            if (!push) status("Clipboard");
        } else if (state == "unavailable") {
            connected = armed = false;
            push.reset();
            timeout.stop();
            status("No clipboard", false);
        } else if (push && copy == push->revision) {
            bool sent = state == "sent" && !push->cancelled && revision == copy && connected;
            if (sent && push->action != Copy && selected) keys(push->action == Terminal);
            status(sent ? "Copied" : "Copy failed", connected);
            push.reset();
            timeout.stop();
        }
    }
};
}

Clipboard *Clipboard::sunshine(const Profile &p, Session &s, QPushButton &b) {
    return new SunshineClipboard(p, s, b);
}
