#include "roster_stream.h"
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSet>

QString RosterStream::health() const {
    if (!connected) return issue.isEmpty() ? "Connecting" : "Degraded";
    if (!*connected) return "Disconnected";
    return current() && !warning ? "Healthy" : "Degraded";
}

QString RosterStream::explanation() const {
    if (!issue.isEmpty()) return issue;
    if (warning) return "Cotal reported a connection warning.";
    return current() ? "The roster is up to date." : "Waiting for a fresh roster.";
}

void RosterStream::disconnected(const QString &reason) {
    pending.clear();
    discarding = false;
    connected = false;
    if (!reason.isEmpty() || issue.isEmpty())
        issue = reason.isEmpty() ? "The observer stopped." : reason;
}

void RosterStream::append(QByteArrayView bytes) {
    constexpr qsizetype limit = 1 << 20;
    while (!bytes.isEmpty()) {
        auto newline = bytes.indexOf('\n');
        auto part = newline < 0 ? bytes : bytes.first(newline);
        if (!discarding) {
            if (part.size() > limit - pending.size()) {
                issue = "A watch record exceeded 1 MiB.";
                pending.clear();
                discarding = true;
            } else {
                pending.append(part);
            }
        }
        if (newline < 0) break;
        if (!pending.trimmed().isEmpty()) record();
        pending.clear();
        discarding = false;
        bytes = bytes.sliced(newline + 1);
    }
}

void RosterStream::record() {
    const auto message = QJsonDocument::fromJson(pending).object();
    auto malformed = [this] { issue = "Could not read a malformed watch record."; };
    if (!message["stream"].isString() || !message["type"].isString()) return malformed();
    if (message["stream"] != "watch") return;
    const auto type = message["type"].toString();
    const auto target = message["target"].toObject().value("space");
    if (target.isString()) {
        if (target.toString() != space) return;
    } else if (type != "error" && type != "end") return;
    if (message["schemaVersion"].toInt() != 1) {
        issue = "Unsupported watch schema. Check the Cotal version.";
        return;
    }

    const auto data = message["data"].toObject();
    if (type == "error" || type == "end") {
        disconnected(type == "error" ? "The observer reported an error. Check the space and connection." : QString{});
        return;
    }
    if (type == "gap") {
        // A gap in the bounded message feed alone does not invalidate the roster.
        if (data["reason"].toString().startsWith("Observer connection changed"))
            issue = "The observer connection changed. Waiting for a fresh roster.";
        return;
    }
    const bool snapshot = type == "snapshot";
    if (snapshot ? data["filter"] != "roster" : type != "connection") return;
    const auto state = snapshot ? data["connection"].toObject() : data;
    if (!state["connected"].isBool()) return malformed();
    for (auto flag : {"errorReported", "warningReported"})
        if (state.contains(flag) && !state[flag].isBool() && !state[flag].isNull()) return malformed();
    connected = state["connected"].toBool();
    if (snapshot || state["warningReported"].isBool()) warning = state["warningReported"].toBool();
    if (!*connected || state["errorReported"].toBool()) {
        issue = *connected ? "Cotal reported a connection error." : "Cotal lost the connection.";
        return;
    }
    // Only a complete, connected roster can restore focus actions.
    if (!snapshot) return;
    if (!data["agents"].isArray()) return malformed();
    QList<Agent> next;
    QSet<QString> seen;
    for (const auto &value : data["agents"].toArray()) {
        auto a = value.toObject();
        for (auto field : {"reportedStatus", "activity"})
            if (a.contains(field) && !a[field].isString() && !a[field].isNull()) return malformed();
        Agent agent{a["id"].toString(), a["name"].toString(), a["reportedStatus"].toString(), a["activity"].toString()};
        if (agent.id.isEmpty() || !a["name"].isString()) return malformed();
        if (seen.contains(agent.id)) continue;
        seen.insert(agent.id);
        next.append(std::move(agent));
    }
    agents = std::move(next);
    updated = QDateTime::fromString(message["receivedAt"].toString(), Qt::ISODateWithMs);
    if (!updated.isValid()) updated = QDateTime::currentDateTimeUtc();
    issue.clear();
}
