#pragma once

#include <QKeyCombination>
#include <QVariantMap>
#include <QWidget>

class QButtonGroup;
class QCheckBox;
class QLineEdit;
class QSpinBox;

// Throws QString for invalid shortcuts and keys always reserved by Sheprdr.
QKeyCombination parseShortcut(const QString &shortcut);

class Preferences final : public QWidget {
public:
    explicit Preferences(const QByteArray &source, QWidget *parent = nullptr);
    QByteArray apply(QByteArray source) const;

private:
    const QMap<QString, QVariantMap> original;
    QLineEdit *zoom, *local, *executable, *space;
    QCheckBox *numbers, *cotal;
    QButtonGroup *modes;
    QSpinBox *limit;
};
