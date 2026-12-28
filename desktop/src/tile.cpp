#include "tile.h"
#include "clipboard.h"
#include "broadcast.h"
#include "session.h"
#include "shortcuts.h"
#include <QBoxLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include "discovery.h"
#include <QDialog>
#include <QDialogButtonBox>
#include <QPainter>
#include <QPushButton>
#include <QTimer>
#include <QToolButton>

class Screen final : public QWidget {
public:
    Screen(Tile *tile, Session *&session, QKeyCombination release)
        : QWidget(tile), tile(tile), session(session), release(release) {
        setObjectName("screen");
        setFocusPolicy(Qt::ClickFocus);
        setMouseTracking(true);
        setMinimumSize(180, 120);
        setAttribute(Qt::WA_OpaquePaintEvent);
    }

    void present(QImage frame) {
        image = std::move(frame);
        update();
    }
    QImage frame() const { return image; }
    quint64 presented = 0;

    void releaseAll() {
        for (int key : std::exchange(keys, {})) tile->keyInput({Input::Key, key});
        for (int button : std::exchange(buttons, {}))
            session->send({Input::Button, button, false, false, last});
    }

private:
    QRect content() const {
        QSize size = image.size().scaled(this->size(), Qt::KeepAspectRatio);
        return QRect((width() - size.width()) / 2, (height() - size.height()) / 2,
                     size.width(), size.height());
    }

    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.fillRect(rect(), QColor("#090e14"));
        if (!image.isNull()) {
            painter.setRenderHint(QPainter::SmoothPixmapTransform);
            painter.drawImage(content(), image);
            if (painted != image.cacheKey()) {
                painted = image.cacheKey();
                ++presented;
            }
        }
        if (hasFocus() || tile->recipient) {
            painter.setPen(tile->recipient ? QPen(QColor("#ff354b"), 6) : QPen(QColor("#50d9be"), 2));
            painter.drawRect(rect().adjusted(1, 1, -1, -1));
        }
    }

    void focusInEvent(QFocusEvent *) override {
        syncLocks = true;
        emit tile->routingChanged(true, false);
        if (capture) capture->select(window()->windowHandle());
        update();
    }
    void focusOutEvent(QFocusEvent *) override {
        releaseAll();
        if (capture) capture->select(nullptr);
        emit tile->routingChanged(false, false);
        update();
    }

    bool event(QEvent *event) override {
        if (!session || !isVisible() || image.isNull()) return QWidget::event(event);
        auto type = event->type();
        if (hasFocus() && type == QEvent::ShortcutOverride) {
            event->accept();
            return true;
        }
        if (hasFocus() && (type == QEvent::KeyPress || type == QEvent::KeyRelease)) {
            auto key = static_cast<QKeyEvent *>(event);
            bool down = type == QEvent::KeyPress;
            int code = physicalKey(key->nativeScanCode());
            auto mods = key->modifiers();
            if (tile->profile.clipboardMode != "none" &&
                (key->key() == Qt::Key_V || key->key() == Qt::Key_P) &&
                mods == (Qt::ControlModifier | Qt::AltModifier)) {
                if (down && !key->isAutoRepeat()) {
                    releaseAll();
                    tile->paste(key->key() == Qt::Key_P);
                }
                return true;
            }
            // Use the labelled Z on layouts such as QWERTZ. When the layout
            // produces no ASCII character, accept the configured physical US letter.
            const bool physical = code >= 'A' && code <= 'Z' && code == release.key() &&
                                  (key->key() == 0 || key->key() > Qt::Key_AsciiTilde);
            if (down && !key->isAutoRepeat() && key->modifiers() == release.keyboardModifiers() &&
                (key->key() == release.key() || physical)) {
                tile->setFocus();
                return true;
            }
            if (!code || (key->isAutoRepeat() && (!down || !keys.contains(code)))) return true;
            if (down) keys.insert(code);
            else if (!keys.remove(code)) return true;
            Input input{Input::Key, code, down, key->isAutoRepeat()};
            if (syncLocks) {
                input.locks = keyboardLocks(key->nativeModifiers());
                syncLocks = false;
            }
            tile->keyInput(input);
            return true;
        }
        return QWidget::event(event);
    }

    bool locate(QPoint point) {
        auto area = content();
        if (!area.isValid() || (!area.contains(point) && buttons.isEmpty())) return false;
        point -= area.topLeft();
        last = {qBound(0, point.x() * image.width() / area.width(), image.width()-1),
                qBound(0, point.y() * image.height() / area.height(), image.height()-1)};
        return true;
    }

    void mouseMoveEvent(QMouseEvent *event) override {
        if (hasFocus() && locate(event->position().toPoint()))
            session->send({Input::Move, 0, false, false, last});
    }

    void mousePressEvent(QMouseEvent *event) override { button(event, true); }
    void mouseReleaseEvent(QMouseEvent *event) override { button(event, false); }
    void button(QMouseEvent *event, bool down) {
        int code = 0;
        switch (event->button()) {
        case Qt::LeftButton: code = 1; break;
        case Qt::MiddleButton: code = 2; break;
        case Qt::RightButton: code = 3; break;
        default: return;
        }
        if (!locate(event->position().toPoint())) {
            if (down) parentWidget()->setFocus(Qt::MouseFocusReason);
            return;
        }
        if (down) {
            setFocus(Qt::MouseFocusReason);
            buttons.insert(code);
        } else if (!buttons.remove(code)) return;
        session->send({Input::Button, code, down, false, last});
    }

    void wheelEvent(QWheelEvent *event) override {
        if (hasFocus() && locate(event->position().toPoint())) {
            session->send({Input::Wheel, 0, false, false, last, event->angleDelta()});
            event->accept();
        } else event->ignore();
    }

    Tile *tile;
    Session *&session;
    QKeyCombination release;
    std::unique_ptr<ShortcutCapture> capture = createCapture([this](bool active) {
        if (hasFocus()) emit tile->routingChanged(true, active);
    });
    QImage image;
    qint64 painted = 0;
    QSet<int> keys, buttons;
    bool syncLocks = true;
    QPoint last;
};

Tile::Tile(Profile p, CredentialStore &credentials)
    : profile(std::move(p)), store(credentials) {
    setFocusPolicy(Qt::ClickFocus);
    auto layout = new QVBoxLayout(this);
    auto header = new QHBoxLayout;
    auto title = new QLabel(profile.label);
    title->setTextFormat(Qt::PlainText);
    title->setObjectName("title");
    title->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    title->setToolTip(profile.label.toHtmlEscaped());
    state = new QLabel(profile.app.isEmpty() ? "RDP" : "Sunshine");
    state->setObjectName("state");
    action = new QPushButton("Connect");
    action->setObjectName("connection");
    header->addWidget(title, 1);
    header->addWidget(state);
    listen = new QToolButton;
    listen->setObjectName("listen");
    listen->setCheckable(true);
    listen->setEnabled(false);
    listen->setText("Muted");
    listen->setToolTip("Listen to this desktop");
    listen->setFocusPolicy(Qt::NoFocus);
    listen->setStyleSheet("QToolButton:checked { background: #50d9be; color: #102328; }");
    header->addWidget(listen);
    connect(listen, &QToolButton::toggled, this, [this](bool enabled) {
        listen->setText(enabled ? "Sound" : "Muted");
        listen->setToolTip(enabled ? "Mute this desktop" : "Listen to this desktop");
    });
    newPassword = new QPushButton("New password");
    newPassword->setObjectName("newPassword");
    newPassword->setVisible(!profile.username.isEmpty());
    header->addWidget(newPassword);
    copy = new QPushButton("Clipboard");
    copy->setObjectName("clipboard");
    copy->setFocusPolicy(Qt::NoFocus);
    copy->setToolTip("Send clipboard without pasting. Ctrl+Alt+V to paste, Ctrl+Alt+P for terminals.");
    copy->setEnabled(false);
    copy->setVisible(profile.clipboardMode != "none");
    header->addWidget(copy);
    connect(copy, &QPushButton::clicked, this, [this] {
        if (clipboard && !broadcast) clipboard->send(Clipboard::Copy);
    });
    connect(this, &Tile::routingChanged, this, [this](bool active, bool) {
        if (clipboard && !broadcast) clipboard->focus(active);
    });
    header->addWidget(action);
    layout->addLayout(header);

    notice = new QWidget;
    notice->setObjectName("notice");
    auto body = new QVBoxLayout(notice);
    body->setContentsMargins(24, 24, 24, 24);
    body->addStretch();
    message = new QLabel("Ready to connect");
    message->setTextFormat(Qt::PlainText);
    message->setWordWrap(true);
    message->setAlignment(Qt::AlignCenter);
    message->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    body->addWidget(message);
    cancelRetry = new QPushButton("Cancel retry");
    cancelRetry->setObjectName("cancelRetry");
    cancelRetry->hide();
    body->addWidget(cancelRetry, 0, Qt::AlignCenter);
    watchNetwork();
    message->setObjectName("message");
    secret = new QLineEdit;
    secret->setEchoMode(QLineEdit::Password);
    secret->setPlaceholderText("Password");
    secret->setMaxLength(1024);
    secret->hide();
    body->addWidget(secret);
    accept = new QPushButton;
    accept->setObjectName("accept");
    accept->hide();
    body->addWidget(accept, 0, Qt::AlignCenter);
    doctor = new QPushButton("Connection Doctor");
    doctor->setObjectName("doctor");
    doctor->hide();
    body->addWidget(doctor, 0, Qt::AlignCenter);
    connect(doctor, &QPushButton::clicked, this, &Tile::diagnose);
    body->addStretch();
    layout->addWidget(notice, 1);
    screen = new Screen(this, session, profile.releaseKey);
    screen->hide();
    layout->addWidget(screen, 1);

    connect(action, &QPushButton::clicked, this, [this] { toggle(); });
    connect(newPassword, &QPushButton::clicked, this, [this] { toggle(true); });
    connect(secret, &QLineEdit::returnPressed, accept, &QPushButton::click);
    connect(accept, &QPushButton::clicked, this, [this] {
        auto reply = secret->isVisible() ? secret->text().toUtf8() : QByteArray("approved");
        if (reply.isEmpty()) return;
        showStatus("Connecting…");
        session->answer(reply);
    });
    auto timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, [this] {
        if (!session || !action->isEnabled()) return;
        bool audible = listen->isChecked() && !window()->isMinimized() &&
                       screen->isVisible() && !screen->visibleRegion().isEmpty();
        session->setAudio(audible);
        auto picture = session->takeFrame();
        if (picture.image.isNull()) return;
        listen->setEnabled(true);
        state->setText((profile.app.isEmpty() ? "RDP · " : "Sunshine · ") + picture.decoder);
        if (screen->isHidden()) QTimer::singleShot(0, this, &Tile::stateChanged);
        screen->present(std::move(picture.image));
        eligible = profile.autoReconnect;
        delay = 2;
        notice->hide();
        screen->show();
        if (!clipboard && profile.clipboardMode != "none") {
            clipboard = profile.app.isEmpty() ? Clipboard::rdp(profile, *session, *copy)
                                              : Clipboard::sunshine(profile, *session, *copy);
            if (broadcast) clipboard->broadcast(true, recipient);
            else clipboard->focus(screen->hasFocus());
        }
    });
    timer->start(16);
}

bool Tile::ready() const {
    return !screen->isHidden();
}

void Tile::focusDesktop() {
    if (ready() && screen->isEnabled()) screen->setFocus();
    else setFocus();
}

QImage Tile::frame() const {
    return ready() ? screen->frame() : QImage{};
}

quint64 Tile::presentedFrames() const {
    return screen->presented;
}

QWidget *Tile::picture() const { return screen; }

void Tile::setBroadcast(Broadcast *group, bool selected) {
    screen->releaseAll();
    broadcast = group;
    recipient = selected;
    if (clipboard) clipboard->broadcast(group != nullptr, selected);
    screen->update();
}

void Tile::keyInput(const Input &event) {
    if (broadcast && recipient) broadcast->key(event);
    else if (!broadcast && session) session->send(event);
}

void Tile::paste(bool terminal) {
    if (broadcast && recipient) broadcast->paste(terminal);
    else if (!broadcast) pasteHere(terminal);
}

void Tile::pasteHere(bool terminal) {
    if (clipboard) clipboard->send(terminal ? Clipboard::Terminal : Clipboard::Paste);
}

void Tile::closeClipboard() {
    delete std::exchange(clipboard, nullptr);
    copy->setEnabled(false);
    copy->setText("Clipboard");
}

Tile::~Tile() {
    closeClipboard();
    if (session) {
        screen->releaseAll();
        session->cancel();
        session->wait();
        delete session;
    }
}

void Tile::diagnose() {
    auto dialog = new QDialog(this);
    dialog->setWindowTitle("Connection Doctor");
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    auto layout = new QVBoxLayout(dialog);
    auto reason = profile.label + "  ·  " + profile.host + "  ·  " + QString::number(profile.port) +
                  "\n" + message->text() + "\n\n";
    auto report = new QLabel(reason + "Checking the desktop service…");
    report->setObjectName("doctorReport");
    report->setTextFormat(Qt::PlainText);
    report->setWordWrap(true);
    report->setMinimumWidth(360);
    layout->addWidget(report);
    auto buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    auto retry = buttons->addButton("Retry", QDialogButtonBox::AcceptRole);
    auto edit = buttons->addButton("Edit Profile", QDialogButtonBox::ActionRole);
    edit->setObjectName("editProfile");
    retry->setObjectName("retryDesktop");
    layout->addWidget(buttons);
    connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    connect(retry, &QPushButton::clicked, dialog, [this, dialog] {
        dialog->accept();
        if (!session) toggle();
    });
    connect(edit, &QPushButton::clicked, dialog, [this, dialog] {
        dialog->accept();
        emit editProfile(profile.id);
    });

    // The same limited service check as Setup, with no credentials or trust changes.
    auto result = std::make_shared<QString>();
    auto worker = QThread::create([p = profile, result] {
        try {
            *result = testDesktop(p.host, p.port, !p.app.isEmpty());
            *result += "\nCheck the saved account or pairing. Verify any certificate change on the host.";
        } catch (const QString &error) {
            *result = error + "\nCheck the address and port in Setup, network access and the desktop service.";
        }
    });
    connect(worker, &QThread::finished, dialog, [report, result, reason] { report->setText(reason + *result); });
    dialog->open();
    startDiscovery(worker);
}

void Tile::showStatus(QString text) {
    closeClipboard();
    // Qt otherwise tabs to a neighbouring connection button when a focused
    // widget disappears. Never take focus from another active desktop.
    if (isAncestorOf(window()->focusWidget())) setFocus();
    screen->hide();
    secret->clear();
    secret->hide();
    accept->hide();
    message->setText(text);
    notice->show();
}

void Tile::toggle(bool replacePassword) {
    cancelRecovery();
    switchSession(replacePassword, false);
}

void Tile::switchSession(bool replacePassword, bool retrying) {
    if (session) {
        screen->releaseAll();
        showStatus("Disconnecting…");
        action->setEnabled(false);
        session->cancel();
        return;
    }
    showStatus("Connecting…");
    doctor->hide();
    action->setText("Disconnect");
    newPassword->hide();
    session = new Session(profile, store, replacePassword);
    if (retrying) session->requireSavedLogin();
    connect(session, &Session::prompt, this, [this](QString text, QString label, bool password) {
        if (!action->isEnabled()) return;
        showStatus(text);
        secret->setVisible(password);
        accept->setText(label);
        accept->show();
        if (password && window()->focusWidget() == this) secret->setFocus();
    });
    connect(session, &Session::status, this, &Tile::showStatus);
    connect(session, &QThread::finished, this, [this] {
        closeClipboard();
        screen->releaseAll();
        screen->hide();
        const bool networkFailure = session->networkFailure();
        screen->present({});
        notice->show();
        session->setAudio(false);
        listen->setChecked(false);
        listen->setEnabled(false);
        session->deleteLater();
        session = nullptr;
        emit stateChanged();
        state->setText(profile.app.isEmpty() ? "RDP" : "Sunshine");
        newPassword->setVisible(!profile.username.isEmpty());
        doctor->setVisible(action->isEnabled() && message->text() != "Disconnected");
        action->setText("Reconnect");
        action->setEnabled(true);
        sessionEnded(networkFailure);
    });
    session->start();
    emit stateChanged();
}
