#include "roster.h"
#include <QLabel>
#include <QListWidget>
#include <QMenu>
#include <QPushButton>
#include <QScrollBar>
#include <QStyle>
#include <QVBoxLayout>

namespace {
constexpr int agentIndex = Qt::UserRole + 1;

// Keep identity matching separate from the clipped, single-line display.
QString display(QString text, const QString &fallback = {}) {
    text = text.simplified();
    text.removeIf([](QChar c) {
        return c.category() == QChar::Other_Control ||
               (c.category() == QChar::Other_Format && c != QChar(0x200c) && c != QChar(0x200d));
    });
    if (text.isEmpty()) return fallback;
    if (text.size() <= 160) return text;
    text.truncate(text.at(159).isHighSurrogate() ? 159 : 160);
    return text + "…";
}
}

Roster::Roster(const Document &document)
    : QDockWidget("Cotal Mesh"), document(document), watch(document.cotal) {
    setObjectName("cotalMesh");
    setFeatures(NoDockWidgetFeatures);
    health = new QPushButton;
    health->setObjectName("meshHealth");
    health->setCheckable(true);
    health->setToolTip("Inspect the connection and restart the observer");
    setTitleBarWidget(health);
    auto body = new QWidget;
    body->setObjectName("rosterBody");
    auto layout = new QVBoxLayout(body);
    layout->setContentsMargins(9, 6, 9, 10);
    layout->setSpacing(8);
    auto inspector = new QWidget;
    auto info = new QVBoxLayout(inspector);
    info->setContentsMargins(4, 4, 4, 4);
    details = new QLabel;
    details->setObjectName("meshDetails");
    details->setTextFormat(Qt::PlainText);
    details->setWordWrap(true);
    details->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    info->addWidget(details);
    auto restart = new QPushButton("Restart Watch");
    restart->setObjectName("restartWatch");
    info->addWidget(restart);
    inspector->hide();
    connect(health, &QPushButton::toggled, inspector, &QWidget::setVisible);
    connect(restart, &QPushButton::clicked, &watch, &RosterWatch::restart);
    layout->addWidget(inspector);

    list = new QListWidget;
    list->setObjectName("agentRoster");
    list->setAccessibleName("Cotal agents");
    list->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    list->setUniformItemSizes(true);
    list->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    auto select = [this](QListWidgetItem *item) {
        if (!watch.roster().current()) return;
        auto id = item->data(Qt::UserRole).toString();
        if (!id.isEmpty()) emit focusRequested(id);
    };
    connect(list, &QListWidget::itemClicked, this, select);
    connect(list, &QListWidget::itemActivated, this, select);
    layout->addWidget(list, 1);
    assign = new QPushButton("Assign Agent to Tile…");
    assign->setObjectName("assignAgent");
    connect(list, &QListWidget::currentItemChanged, this, [this](QListWidgetItem *item) {
        assign->setEnabled(watch.roster().current() && item && item->data(agentIndex).isValid());
    });
    connect(assign, &QPushButton::clicked, this, [this] {
        assignAgent(assign->mapToGlobal(QPoint(0, assign->height())));
    });
    list->setContextMenuPolicy(Qt::CustomContextMenu);
    connect(list, &QListWidget::customContextMenuRequested, this, [this](QPoint point) {
        list->setCurrentItem(list->itemAt(point));
        assignAgent(list->viewport()->mapToGlobal(point));
    });
    layout->addWidget(assign);
    setWidget(body);
    setStyleSheet(R"(
        QWidget#rosterBody { background: #171d26; }
        QLabel#meshDetails { color: #b0c7dc; font-size: 13px; }
        QPushButton { background: #293548; color: #e5ebf3; border: 1px solid #46566e;
                      font-size: 14px; padding: 7px; border-radius: 6px; }
        QPushButton#meshHealth { text-align: left; font-weight: 600; padding: 10px 14px;
                                 border-radius: 0; border-color: #293548; }
        QPushButton#meshHealth[state="Healthy"] { color: #50d9be; }
        QPushButton#meshHealth[state="Degraded"] { color: #ffcf75; }
        QPushButton#meshHealth[state="Disconnected"] { color: #ffa4a4; }
        QPushButton:hover, QPushButton#meshHealth:checked { background: #384860; }
        QPushButton:focus, QPushButton#meshHealth:focus { border-color: #50d9be; }
        QPushButton:disabled { color: #9aa9bd; }
        QListWidget { background: #0e141d; color: #e5ebf3; border: 1px solid #293548;
                      border-radius: 6px; font-size: 14px; padding: 4px; }
        QListWidget::item { padding: 6px; border-radius: 4px; }
        QListWidget::item:hover { background: #293548; }
        QListWidget::item:selected { background: #24514f; color: white; }
        QListWidget:disabled { color: #9aa9bd; }
    )");

    connect(&watch, &RosterWatch::changed, this, &Roster::refresh);
    watch.restart();
}

RosterStream::Agent Roster::selected() const {
    auto item = list->currentItem();
    if (!item || !item->data(agentIndex).isValid()) return {};
    return displayed.value(item->data(agentIndex).toInt());
}

void Roster::assignAgent(const QPoint &position) {
    auto agent = selected();
    if (!watch.roster().current() || agent.id.isEmpty()) return;
    auto previous = document.cotal.agentTiles.value(agent.name);
    auto menu = new QMenu(this);
    menu->setObjectName("agentTiles");
    connect(menu, &QMenu::aboutToHide, menu, &QObject::deleteLater);
    menu->addSection(display(agent.name, "Unnamed agent").replace('&', "&&"));
    for (const auto &tile : document.all) {
        auto action = menu->addAction(display(tile.label + " · " + tile.id).replace('&', "&&"));
        action->setData(tile.id);
        action->setCheckable(true);
        action->setChecked(tile.id == previous);
    }
    if (!previous.isEmpty()) {
        menu->addSeparator();
        menu->addAction("Remove Assignment")->setData(QString{});
    }
    // A roster update or restart can arrive while the menu is open.
    auto stillSelected = [this, agent, previous] {
        const auto now = selected();
        return watch.roster().current() && agent.id == now.id && agent.name == now.name &&
               document.cotal.agentTiles.value(agent.name) == previous;
    };
    connect(&watch, &RosterWatch::changed, menu, [menu, stillSelected] {
        if (!stillSelected()) menu->close();
    });
    connect(menu, &QMenu::triggered, this, [this, agent, stillSelected](QAction *choice) {
        if (stillSelected() && choice->data().isValid())
            emit assignmentRequested(agent.name, choice->data().toString());
    });
    menu->popup(position);
}

void Roster::refresh() {
    const auto &roster = watch.roster();
    const auto state = roster.health();
    if (health->property("state") != state) {
        health->setText("Cotal Mesh  ·  " + state);
        health->setProperty("state", state);
        health->style()->unpolish(health);
        health->style()->polish(health);
    }
    QString time = roster.updated.isValid() ? roster.updated.toUTC().toString(Qt::ISODate) : "None yet";
    details->setText("Space · " + display(document.cotal.space) + "\nLast snapshot · " + time +
                     "\n" + roster.explanation());
    list->setEnabled(roster.current());
    if (displayed != roster.agents || roster.agents.isEmpty()) renderRows();
    auto item = list->currentItem();
    assign->setEnabled(roster.current() && item && item->data(agentIndex).isValid());
}

void Roster::renderRows() {
    const auto &roster = watch.roster();
    const auto previous = selected();
    const int position = list->verticalScrollBar()->value();
    displayed = roster.agents;
    list->clear();
    auto heading = [this](const QString &title) {
        auto header = new QListWidgetItem(title, list);
        auto font = header->font();
        font.setBold(true);
        header->setFont(font);
        header->setForeground(QColor("#b0c7dc"));
        header->setFlags(Qt::ItemIsEnabled);
    };
    if (displayed.isEmpty()) {
        heading(roster.current() ? "No agents in this space" : "Waiting for the roster…");
        return;
    }
    QMap<QString, QList<int>> mapped;
    QList<int> mac, unassigned;
    const auto ids = document.order();
    for (int i = 0; i < displayed.size(); ++i) {
        const auto &name = displayed[i].name;
        const auto id = document.cotal.agentTiles.value(name);
        if (ids.contains(id)) mapped[id] << i;
        else if (document.fields(id).value("kind") == "mac_anchor" ||
                 (id.isEmpty() && (name.startsWith("mac-", Qt::CaseInsensitive) ||
                                    name.compare("spark", Qt::CaseInsensitive) == 0))) mac << i;
        else unassigned << i;
    }
    auto group = [&](const QString &label, const QList<int> &rows, const QString &id = {}) {
        if (rows.isEmpty()) return;
        heading(display(label));
        for (int index : rows) {
            const auto &agent = displayed.at(index);
            auto caption = display(agent.name, "Unnamed agent") + "  ·  " + display(agent.status, "Unknown");
            auto item = new QListWidgetItem(caption, list);
            item->setData(Qt::UserRole, id);
            item->setData(agentIndex, index);
            if (agent.id == previous.id && agent.name == previous.name) list->setCurrentItem(item);
            auto tip = caption + "\n" + display(label) + "\n" + display(agent.activity);
            item->setToolTip("<p>" + tip.trimmed().toHtmlEscaped().replace('\n', "<br>") + "</p>");
        }
    };
    for (const auto &p : document.all) group(p.label, mapped.value(p.id), p.id);
    group("Mac", mac);
    group("Unassigned", unassigned);
    // Selecting an early row can reset the range before later rows exist.
    // Lay out the complete list before restoring the pixel offset.
    list->doItemsLayout();
    list->verticalScrollBar()->setValue(position);
}
