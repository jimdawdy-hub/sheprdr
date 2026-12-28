#include "settings_io.h"
#include <QRegularExpression>
#include <algorithm>
#include <set>
#include <sstream>
#include <toml.hpp>

namespace {
[[noreturn]] void unsafeLayout() {
    throw QString("Cannot safely edit this TOML layout. Use separate table headers and [[tiles]] entries.");
}

toml::table parse(const QByteArray &source) {
    if (!source.isValidUtf8()) throw QString("Settings must be valid UTF-8.");
    try {
        return toml::parse(std::string_view(source.constData(), source.size()));
    } catch (const toml::parse_error &error) {
        throw QString("Invalid TOML on line %1.").arg(error.source().begin.line);
    }
}

std::string utf8(const QString &text) {
    if (!text.isValidUtf16()) throw QString("Invalid Unicode in settings.");
    return text.toStdString();
}

toml::table newValues(const QVariantMap &changes) {
    toml::table values;
    for (const auto &[key, value] : changes.asKeyValueRange()) {
        const auto name = utf8(key);
        switch (value.typeId()) {
        case QMetaType::UnknownType: break; // removal
        case QMetaType::QString: values.insert(name, utf8(value.toString())); break;
        case QMetaType::Int: values.insert(name, value.toInt()); break;
        case QMetaType::Bool: values.insert(name, value.toBool()); break;
        case QMetaType::QStringList: {
            toml::array list;
            for (const auto &item : value.toStringList()) list.push_back(utf8(item));
            values.insert(name, std::move(list));
            break;
        }
        default: throw QString("Unsupported settings value.");
        }
    }
    return values;
}

QByteArray format(const toml::node &value) {
    if (auto list = value.as_array()) {
        QByteArrayList items;
        for (const auto &item : *list) items << format(item);
        return '[' + items.join(", ") + ']';
    }
    std::ostringstream out;
    out << toml::toml_formatter(value, toml::format_flags::allow_unicode_strings);
    return QByteArray::fromStdString(out.str());
}

toml::table &tileFor(toml::table &doc, const QString &tileId, const QVariantMap &changes) {
    const auto id = utf8(tileId);
    const auto proposed = changes.value("id");
    if (tileId.trimmed().isEmpty() || (changes.contains("id") &&
        (proposed.typeId() != QMetaType::QString || proposed.toString() != tileId)))
        throw QString("Missing or mismatched tile id.");

    if (!doc.contains("tiles")) doc.insert("tiles", toml::array{});
    auto tiles = doc["tiles"].as_array();
    if (!tiles) unsafeLayout();
    std::set<std::string> seen;
    toml::table *found = nullptr;
    for (auto &entry : *tiles) {
        auto tile = entry.as_table();
        if (!tile || tile->is_inline()) unsafeLayout();
        auto key = tile->get_as<std::string>("id");
        if (!key || key->get().empty() || !seen.insert(key->get()).second)
            throw QString("Missing or duplicate tile id.");
        if (key->get() == id) found = tile;
    }
    if (found) return *found;
    if (!proposed.isValid()) throw QString("Tile no longer exists.");
    return tiles->emplace_back<toml::table>();
}

// toml++ counts Unicode code points, starting after a possible UTF-8 BOM.
// Keep all edits in byte offsets into the original, unnormalized document.
struct Positions {
    const QByteArray &source;
    QList<qsizetype> starts;

    explicit Positions(const QByteArray &bytes) : source(bytes) {
        starts << (source.startsWith("\xef\xbb\xbf") ? 3 : 0);
        for (qsizetype i = 0; i < source.size(); ++i)
            if (source[i] == '\n') starts << i + 1;
    }

    qsizetype offset(toml::source_position pos) const {
        if (!pos || pos.line > starts.size()) unsafeLayout();
        auto i = starts[pos.line - 1];
        for (toml::source_index col = 1; col < pos.column; ++col) {
            if (i >= source.size() || source[i] == '\n') unsafeLayout();
            do { ++i; } while (i < source.size() && (source[i] & 0xc0) == 0x80);
        }
        return i;
    }

    qsizetype afterLine(toml::source_position pos) const {
        return starts.value(pos.line, source.size());
    }

    // Only the gaps between parsed list items can contain real comments.
    // Keep those as standalone lines if the list is replaced or removed.
    QByteArray comments(const toml::array &list) const {
        QByteArray kept;
        auto from = offset(list.source().begin);
        const auto gapTo = [&](qsizetype end) {
            auto gap = QByteArrayView(source).sliced(from, end - from);
            while (gap.contains('#')) {
                gap = gap.sliced(gap.indexOf('#'));
                const auto length = gap.indexOf('\n') + 1;
                if (!length) unsafeLayout();
                kept += gap.first(length);
                gap = gap.sliced(length);
            }
        };
        for (const auto &item : list) {
            if (!item.is_string()) unsafeLayout();
            gapTo(offset(item.source().begin));
            from = offset(item.source().end);
        }
        gapTo(offset(list.source().end));
        return kept;
    }
};

struct Edit {
    qsizetype begin, end;
    QByteArray text;
};
}

QByteArray patchSettings(QByteArray source, const QString &section, const QVariantMap &changes,
                         const QString &tileId) {
    static const QRegularExpression bare(R"(\A[A-Za-z0-9_-]+\z)");
    const bool agents = section == "cotal.agent_tiles";
    if ((!agents && !bare.match(section).hasMatch()) || (section != "tiles" && !tileId.isEmpty())) unsafeLayout();
    auto doc = parse(source);
    const auto values = newValues(changes);
    toml::table *target = nullptr;
    if (section == "tiles") {
        target = &tileFor(doc, tileId, changes);
    } else {
        auto parent = &doc;
        if (agents) {
            if (!doc.contains("cotal")) doc.insert("cotal", toml::table{});
            parent = doc["cotal"].as_table();
            if (!parent || parent->is_inline()) unsafeLayout();
        }
        const auto name = agents ? "agent_tiles" : utf8(section);
        if (!parent->contains(name)) {
            if (values.empty()) return source;
            parent->insert(name, toml::table{});
        }
        target = (*parent)[name].as_table();
        if (!target || target->is_inline()) unsafeLayout();
    }

    const Positions positions(source);
    auto header = target->source().begin;
    if (header && source.at(positions.offset(header)) != '[') unsafeLayout();
    // An implicit parent, e.g. cotal in [cotal.agent_tiles], shares a header
    // line with its child's key. Give it a separate header when adding fields.
    for (const auto &[child, value] : *target) {
        if (child.source().begin.line == header.line) {
            header = {};
            break;
        }
    }
    const QByteArray newline = source.contains("\r\n") ? "\r\n" : "\n";
    QByteArray additions;
    QList<Edit> edits;
    for (auto it = changes.cbegin(); it != changes.cend(); ++it) {
        const auto key = utf8(it.key());
        const auto replacement = values[key];
        if ((*target)[key] == replacement) continue;
        const auto field = target->find(key);
        if (field == target->end()) {
            const auto spelling = agents || section == "workspaces" || !bare.match(it.key()).hasMatch()
                ? format(toml::value(key)) : it.key().toUtf8();
            additions += spelling + " = " + format(*replacement.node()) + newline;
        } else {
            const auto &node = field->second;
            if (node.is_table()) unsafeLayout();
            const auto region = node.source();
            const auto begin = positions.offset(region.begin);
            const auto end = positions.offset(region.end);
            const auto first = positions.starts.at(field->first.source().begin.line - 1);
            const auto comments = node.is_array() ? positions.comments(*node.as_array()) : QByteArray{};
            if (replacement) {
                auto text = format(*replacement.node());
                if (!comments.isEmpty()) text.prepend(comments + source.sliced(first, begin - first));
                edits.append({comments.isEmpty() ? begin : first, end, text});
            } else {
                const auto last = positions.afterLine(region.end);
                // Leave an inline comment in place as a standalone comment.
                const auto suffix = source.sliced(end, last - end);
                edits.append({first, last, suffix.contains('#') ? comments + suffix : comments});
            }
        }
        if (replacement) target->insert_or_assign(key, replacement);
        else target->erase(key);
    }

    // Offsets remain valid when later fields are patched first. Insertions go
    // immediately below the header so a nested table can never capture them.
    std::sort(edits.begin(), edits.end(), [](const Edit &a, const Edit &b) { return a.begin > b.begin; });
    for (const auto &edit : edits) source.replace(edit.begin, edit.end - edit.begin, edit.text);
    if (!additions.isEmpty()) {
        if (header) {
            const auto at = positions.afterLine(header);
            if (source[at - 1] != '\n') additions.prepend(newline);
            source.insert(at, additions);
        } else {
            if (source.size() > positions.starts.first()) source += newline;
            source += section == "tiles" ? "[[tiles]]" : '[' + section.toUtf8() + ']';
            source += newline + additions;
        }
    }
    if (parse(source) != doc) unsafeLayout();
    return source;
}
