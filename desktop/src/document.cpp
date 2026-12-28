#include "document.h"
#include "preferences.h"
#include "settings_io.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>
#include <QKeySequence>
#include <QScopeGuard>
#include <algorithm>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#include <toml.hpp>

static QByteArray readFile(const QString &path) {
    QFile input(path);
    if (!input.open(QIODevice::ReadOnly)) throw QString("Cannot open the workspace.");
    auto text = input.read(1048577);
    if (input.error() != QFileDevice::NoError || text.size() > 1048576)
        throw QString("Cannot read the workspace. The limit is 1 MiB.");
    return text;
}

Document::Document(const QString &path) {
    QFileInfo info(path);
    exists = info.exists();
    file = exists ? info.canonicalFilePath() : info.absoluteFilePath();
    if (file.isEmpty() || (!exists && info.isSymLink()) || (exists && !info.isFile()))
        throw QString("Expected a workspace file.");
    if (exists) { load(readFile(file)); return; }
    Q_INIT_RESOURCE(starter);
    auto base = readFile(":/starter.toml");
    load(patchSettings(base, "window", {{"zoom_hotkey", "ctrl+opt+z"}, {"mac_hotkey", "ctrl+opt+m"}}));
}

void Document::load(const QByteArray &text) {
    if (text.size() > 1048576) throw QString("The workspace exceeds 1 MiB.");
    all = profiles(text, true);
    auto doc = toml::parse(std::string_view(text.constData(), text.size()));
    values.clear();
    cotal = {};
    const auto integration = doc["cotal"];
    cotal.enabled = integration["enabled"].value_exact<bool>().value_or(false);
    // A mistyped override must never launch the default executable or space.
    if (integration["executable"])
        cotal.executable = QString::fromStdString(integration["executable"].value_or(std::string{}));
    if (integration["space"])
        cotal.space = QString::fromStdString(integration["space"].value_or(std::string{}));
    if (const auto assignments = integration["agent_tiles"].as_table()) {
        for (const auto &[name, tile] : *assignments)
            if (tile.is_string())
                cotal.agentTiles.insert(QString::fromStdString(std::string(name.str())),
                                        QString::fromStdString(tile.as_string()->get()));
    }
    auto window = doc["window"];
    release = QString::fromStdString(window["mac_hotkey"].value_or(std::string("ctrl+opt+shift+z")));
    zoom = QString::fromStdString(window["zoom_hotkey"].value_or(std::string("ctrl+opt+z")));
    numbers = window["number_shortcuts"].value_or(true);
    QStringList warnings;
    auto resolve = [&](QString &text, QString field, const QString &fallback,
                       QKeyCombination reserved = {}) {
        try {
            auto keys = parseShortcut(text);
            if (keys != reserved) return keys;
        } catch (const QString &) {
            // An unsupported binding must not lock the user out of Settings.
        }
        text = fallback;
        auto keys = parseShortcut(text);
        warnings << "Using " + QKeySequence(keys).toString() + " for window." + field +
                    ". Check Settings.";
        return keys;
    };
    auto overview = resolve(zoom, "zoom_hotkey", "ctrl+opt+z");
    auto key = resolve(release, "mac_hotkey", overview == parseShortcut("ctrl+opt+m") ?
                       "ctrl+opt+r" : "ctrl+opt+m", overview);
    shortcutWarning = warnings.join(" ");
    for (auto &profile : all) profile.releaseKey = key;
    if (auto tiles = doc["tiles"].as_array()) {
        for (auto &tile : *tiles) {
            auto id = QString::fromStdString((*tile.as_table())["id"].value_or(std::string{}));
            if (id.isEmpty() || values.contains(id)) throw QString("Missing or duplicate tile ID.");
            auto &fields = values[id];
            for (const auto &[name, node] : *tile.as_table()) {
                auto key = QString::fromStdString(std::string(name.str()));
                if (node.is_boolean()) fields[key] = node.as_boolean()->get();
                if (node.is_string()) fields[key] = QString::fromStdString(node.as_string()->get());
                if (node.is_integer()) fields[key] = int(node.as_integer()->get());
            }
        }
    }
    auto ids = [&](const toml::node *raw, bool group = false) {
        QStringList result;
        if (!raw) return result;
        const auto list = raw->as_array();
        const QString section = group ? "workspaces" : "navigator";
        if (!list) throw QString("Expected a list of desktop IDs in [%1].").arg(section);
        for (const auto &v : *list) {
            auto id = QString::fromStdString(v.value_or(std::string{}));
            if (!values.contains(id) || result.contains(id) ||
                (group && values.value(id).value("kind") == "mac_anchor"))
                throw QString("Invalid or duplicate desktop ID in [%1].").arg(section);
            result << id;
        }
        return result;
    };
    saved = ids(doc["navigator"]["order"].node());
    hidden = ids(doc["navigator"]["hidden"].node());
    workspaces.clear();
    if (auto groups = doc.get("workspaces")) {
        if (!groups->is_table()) throw QString("Expected a [workspaces] table.");
        for (const auto &[key, members] : *groups->as_table()) {
            auto name = QString::fromStdString(std::string(key.str()));
            if (name.trimmed().isEmpty()) throw QString("Enter a workspace name.");
            workspaces.insert(name, ids(&members, true));
        }
    }
    QHash<QString, int> rank;
    for (int i = 0; i < saved.size(); ++i) rank.insert(saved[i], i);
    std::stable_sort(all.begin(), all.end(), [&](const Profile &a, const Profile &b) {
        return rank.value(a.id, rank.size()) < rank.value(b.id, rank.size());
    });
    source = text;
}

QVariantMap Document::fields(const QString &id) const {
    return values.value(id);
}

QStringList Document::order() const {
    QStringList ids;
    for (const auto &p : all) ids << p.id;
    return ids;
}

QStringList Document::reordered(const QStringList &ids) const {
    // Leave any unsupported kinds in their original slots.
    auto result = saved;
    int next = 0;
    for (auto &id : result)
        if (ids.contains(id)) id = ids.at(next++);
    return result + ids.mid(next);
}

QList<Profile> Document::visible() const {
    auto result = all;
    result.removeIf([this](const Profile &p) { return hidden.contains(p.id); });
    return result;
}

QStringList Document::visibleIds() const {
    QStringList ids;
    for (const auto &profile : all)
        if (!hidden.contains(profile.id)) ids << profile.id;
    return ids;
}

QByteArray Document::arrangement(const QString &name) const {
    const auto desktops = order();
    if (!name.isEmpty() && !workspaces.contains(name)) throw QString("Workspace no longer exists.");
    auto members = name.isEmpty() ? desktops : workspaces.value(name);
    // Only change desktops supported here. Keep other kinds in their saved
    // positions and preserve their hidden state when restoring All Hosts.
    members.removeIf([&](const QString &id) { return !desktops.contains(id); });
    if (members == visibleIds()) return source;
    auto remaining = desktops;
    remaining.removeIf([&](const QString &id) { return members.contains(id); });
    auto removed = hidden;
    removed.removeIf([&](const QString &id) { return desktops.contains(id); });
    return patchSettings(source, "navigator", {{"order", reordered(members + remaining)},
                                                {"hidden", removed + remaining}});
}

void Document::save(const QByteArray &updated) {
    Document next = *this;
    next.load(updated);
    // Lock the directory, matching WorkspaceSettingsStore on the Mac. The
    // config file itself is replaced atomically and has no stable inode.
    auto dir = QFileInfo(file).absolutePath();
    if (!QDir().mkpath(dir)) throw QString("Cannot create the workspace folder.");
    int lock = open(QFile::encodeName(dir).constData(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (lock < 0) throw QString("Cannot open the workspace folder.");
    auto unlock = qScopeGuard([&] { close(lock); });
    if (flock(lock, LOCK_EX | LOCK_NB) != 0) throw QString("Another save is in progress. Try again.");
    QFileInfo info(file);
    if (info.isSymLink() || info.exists() != exists || (exists && readFile(file) != source))
        throw QString("The workspace changed on disk. Reopen it before saving.");
    // An unchanged group still needs the conflict check before reporting success.
    if (exists && updated == source) return;
    QSaveFile output(file);
    if (!output.open(QIODevice::WriteOnly) ||
        !output.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner) ||
        output.write(updated) != updated.size() || !output.commit())
        throw QString("Could not save the workspace. Check the folder permissions.");
    next.exists = true;
    *this = std::move(next);
}
