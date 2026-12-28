#pragma once

#include <QByteArray>
#include <QString>
#include <QVariantMap>

// Patch a table or a [[tiles]] entry without rewriting unrelated settings.
// An invalid QVariant removes a field. Throws QString if the edit is unsafe.
QByteArray patchSettings(QByteArray source, const QString &section, const QVariantMap &changes,
                         const QString &tileId = {});
