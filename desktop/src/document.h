#pragma once
#include "profile.h"
#include <QVariantMap>

class Document {
public:
    explicit Document(const QString &path);
    void save(const QByteArray &updated);
    QVariantMap fields(const QString &id) const;
    QList<Profile> visible() const;
    QStringList visibleIds() const;
    QStringList order() const;
    QStringList reordered(const QStringList &ids) const;
    QByteArray arrangement(const QString &name) const;

    QByteArray source;
    QList<Profile> all;
    QStringList hidden;
    QMap<QString, QStringList> workspaces;
    QString release, zoom, shortcutWarning;
    bool numbers = true;
private:
    void load(const QByteArray &text);
    QString file;
    QStringList saved;
    bool exists;
    QMap<QString, QVariantMap> values;
};
