#include "palette.h"
#include <QHeaderView>
#include <QInputMethodEvent>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QTreeWidget>
#include <QVBoxLayout>
#include <algorithm>
#include <optional>
#include <utility>

namespace {
QString folded(const QString &text) {
    auto normalized = text.normalized(QString::NormalizationForm_KD).toCaseFolded();
    normalized.removeIf([](QChar ch) { return ch.isMark(); });
    return normalized;
}

// Match the Mac palette's ordering: exact, prefix, word boundary, substring,
// then an abbreviation with a penalty for each skipped character.
std::optional<qsizetype> distance(QStringView word, QStringView text) {
    if (text == word) return 0;
    const auto at = text.indexOf(word);
    if (at == 0) return 5;
    if (at > 0) return text[at - 1].isLetter() ? 15 : 10;
    qsizetype next = 0;
    for (const auto letter : word) {
        const auto found = text.indexOf(letter, next);
        if (found < 0) return {};
        next = found + 1;
    }
    return 40 + next - word.size();
}

std::optional<qsizetype> rank(const PaletteCommand &command, const QString &phrase, const QStringList &words) {
    if (words.isEmpty()) return 0;
    const auto title = folded(command.title);
    const auto detail = folded(command.detail);
    qsizetype score = title == phrase ? -20 : 0;
    for (const auto &word : words) {
        auto best = distance(word, title);
        const auto other = distance(word, detail);
        if (other && (!best || *other + 20 < *best)) best = *other + 20;
        if (!best) return {};
        score += *best;
    }
    return score;
}
}

Palette::Palette(QList<PaletteCommand> entries, QWidget *parent)
    : QDialog(parent), commands(std::move(entries)), search(new QLineEdit(this)),
      results(new QTreeWidget(this)), empty(new QLabel("No matching commands", this)) {
    setWindowTitle("Command Palette");
    resize(560, 352);
    auto layout = new QVBoxLayout(this);
    layout->setContentsMargins(14, 14, 14, 10);
    layout->setSpacing(8);
    search->setAccessibleName("Search commands");
    search->setPlaceholderText("Find a desktop or command");
    search->setClearButtonEnabled(true);
    search->installEventFilter(this);
    layout->addWidget(search);

    results->setAccessibleName("Matching commands");
    results->setHeaderLabels({"Command", "Detail"});
    results->setHeaderHidden(true);
    results->header()->setStretchLastSection(false);
    results->header()->setSectionResizeMode(QHeaderView::Stretch);
    results->setRootIsDecorated(false);
    results->setUniformRowHeights(true);
    results->setFocusPolicy(Qt::NoFocus);
    results->setFrameShape(QFrame::NoFrame);
    layout->addWidget(results, 1);
    empty->setObjectName("paletteEmpty");
    empty->setAlignment(Qt::AlignCenter);
    layout->addWidget(empty, 1);
    auto hints = new QLabel("↑ ↓   Select       Enter   Run       Esc   Close", this);
    hints->setAlignment(Qt::AlignRight);
    hints->setAccessibleName("Use arrow keys to select, Enter to run and Escape to close.");
    layout->addWidget(hints);
    setStyleSheet(R"(
        QDialog, QTreeWidget, QLabel { background: #171d26; color: #e5ebf3; font-size: 14px; }
        QLineEdit { background: #293548; color: #e5ebf3; font-size: 15px; padding: 9px 12px;
                    border: 1px solid #50d9be; border-radius: 6px; }
        QTreeWidget::item { padding: 6px; }
        QTreeWidget::item:hover { background: #293548; }
        QTreeWidget::item:selected { background: #235452; color: white; }
        QLabel { color: #b0c7dc; font-size: 12px; }
        QLabel#paletteEmpty { font-size: 14px; }
    )");
    connect(search, &QLineEdit::textChanged, this, &Palette::updateMatches);
    connect(results, &QTreeWidget::itemClicked, this, &Palette::accept);
}

void Palette::showEvent(QShowEvent *event) {
    QDialog::showEvent(event);
    closing = composing = false;
    setProperty("dismissedByFocusLoss", false);
    if (search->text().isEmpty()) updateMatches();
    else search->clear();
    search->setFocus();
}

void Palette::updateMatches() {
    const auto phrase = folded(search->text()).simplified();
    const auto words = phrase.split(' ', Qt::SkipEmptyParts);
    // The original index breaks ties and identifies commands with identical labels.
    QList<std::pair<qsizetype, qsizetype>> matches;
    for (qsizetype i = 0; i < commands.size(); ++i) {
        if (auto score = rank(commands[i], phrase, words)) matches.append({*score, i});
    }
    std::sort(matches.begin(), matches.end());
    results->clear();
    for (const auto &[score, index] : std::as_const(matches)) {
        const auto &command = commands[index];
        auto item = new QTreeWidgetItem(results, {command.title, command.detail});
        item->setData(0, Qt::UserRole, index);
        item->setData(0, Qt::AccessibleTextRole, (command.title + ' ' + command.detail).trimmed());
        item->setTextAlignment(1, Qt::AlignRight | Qt::AlignVCenter);
        item->setForeground(1, QColor("#b0c7dc"));
    }
    results->setVisible(!matches.isEmpty());
    empty->setVisible(matches.isEmpty());
    selectRow(0);
}

void Palette::selectRow(int row) {
    if (auto item = results->topLevelItem(row)) {
        results->setCurrentItem(item);
        results->scrollToItem(item);
    }
}

bool Palette::eventFilter(QObject *watched, QEvent *event) {
    if (watched == search && event->type() == QEvent::InputMethod)
        composing = !static_cast<QInputMethodEvent *>(event)->preeditString().isEmpty();
    if (watched == search && !composing && event->type() == QEvent::KeyPress) {
        auto key = static_cast<QKeyEvent *>(event);
        if (!(key->modifiers() & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier))) {
            const int row = results->indexOfTopLevelItem(results->currentItem());
            switch (key->key()) {
            case Qt::Key_Up: selectRow(row - 1); return true;
            case Qt::Key_Down: selectRow(row + 1); return true;
            case Qt::Key_Enter:
            case Qt::Key_Return: accept(); return true;
            case Qt::Key_Escape: reject(); return true;
            }
        }
    }
    return QDialog::eventFilter(watched, event);
}

bool Palette::event(QEvent *event) {
    if (event->type() == QEvent::WindowDeactivate && isVisible() && !closing) {
        setProperty("dismissedByFocusLoss", true);
        reject();
        return true;
    }
    return QDialog::event(event);
}

void Palette::accept() {
    auto item = results->currentItem();
    if (!item || closing || !isVisible()) return;
    // Closing can delete the dialog or move focus to a different desktop.
    const auto action = commands.at(item->data(0, Qt::UserRole).toLongLong()).action;
    QDialog::accept();
    if (action) action();
}

void Palette::done(int result) {
    if (closing) return;
    closing = true;
    QDialog::done(result);
}
