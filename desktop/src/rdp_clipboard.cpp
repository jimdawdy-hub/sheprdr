#include "clipboard.h"
#include "session.h"
#include <sheprdr_rdp.h>
#include <QApplication>
#include <QBuffer>
#include <QClipboard>
#include <QCryptographicHash>
#include <QDeadlineTimer>
#include <QImageReader>
#include <QMimeData>
#include <QPainter>
#include <QTimer>
#include <QtEndian>
#include <optional>

namespace {
constexpr int maxImage = 64 * 1024 * 1024;

bool valid(QSize s) {
    return !s.isEmpty() && s.width() <= 8192 && s.height() <= 8192 &&
           s.width() * s.height() <= maxImage / 4;
}

struct Item {
    QByteArray data, png;

    static Item text(QString text) {
        if (text.isEmpty()) return {};
        text.replace("\r\n", "\n").replace('\r', '\n').replace("\n", "\r\n");
        QByteArray bytes((text.size() + 1) * 2, Qt::Uninitialized);
        qToLittleEndian<quint16>(text.utf16(), text.size() + 1, bytes.data());
        return {bytes, {}};
    }

    static Item image(const QImage &source) {
        if (!valid(source.size())) return {};
        Item item;
        QBuffer output(&item.png);
        if (!output.open(QIODevice::WriteOnly) || !source.save(&output, "PNG") ||
            item.png.size() > maxImage) return {};
        // CF_DIB is a bottom-up BGRX raster with a 40-byte BITMAPINFOHEADER.
        QImage flat(source.size(), QImage::Format_RGB32);
        if (flat.isNull()) return {};
        flat.fill(Qt::white);
        QPainter painter(&flat);
        painter.drawImage(flat.rect(), source);
        painter.end();
        auto &dib = item.data;
        dib.resize(40 + flat.sizeInBytes());
        quint32 header[] = {40, quint32(flat.width()), quint32(flat.height()), (32u << 16) | 1,
                            0, quint32(flat.sizeInBytes()), 0, 0, 0, 0};
        qToLittleEndian<quint32>(header, 10, dib.data());
        for (int y = 0; y < flat.height(); ++y)
            qToLittleEndian<quint32>(flat.constScanLine(flat.height()-1-y), flat.width(),
                                     dib.data() + 40 + y * flat.bytesPerLine());
        return item;
    }

    QByteArray digest() const {
        return QCryptographicHash::hash(data, QCryptographicHash::Sha256);
    }

    bool offer(SheprdrRDPSession *rdp, bool manual) const {
        auto bytes = reinterpret_cast<const uint8_t *>(data.constData());
        if (png.isEmpty())
            return (manual ? sheprdr_rdp_offer_text : sheprdr_rdp_sync_text)(rdp, bytes, data.size());
        return sheprdr_rdp_offer_image(rdp, reinterpret_cast<const uint8_t *>(png.constData()),
                                       png.size(), bytes, data.size(), manual);
    }
};

// The bridge checks dimensions, exact raster length, depth and compression.
// Decode only the pixels, ignoring all palette and profile metadata.
QImage bitmap(const uint8_t *dib) {
    int w = qFromLittleEndian<qint32>(dib + 4), h = qFromLittleEndian<qint32>(dib + 8);
    int step = qFromLittleEndian<quint16>(dib + 14) / 8;
    auto offset = qFromLittleEndian<quint32>(dib);
    // BITMAPINFOHEADER places three RGB masks before the pixel data.
    if (offset == 40 && qFromLittleEndian<quint32>(dib + 16) == 3) offset += 12;
    auto pixels = dib + offset;
    QImage image(w, qAbs(h), QImage::Format_RGB32);
    if (image.isNull()) return {};
    for (int y = 0; y < image.height(); ++y) {
        auto row = reinterpret_cast<QRgb *>(image.scanLine(h > 0 ? h-1-y : y));
        auto pixel = pixels + y * ((step*w + 3) & ~3);
        for (int x = 0; x < w; ++x, pixel += step) row[x] = qRgb(pixel[2], pixel[1], pixel[0]);
    }
    return image;
}

class RdpClipboard final : public Clipboard {
    QClipboard *board = QApplication::clipboard();
    QSet<QByteArray> explicitCopies;
    QByteArray last;
    Item pending;
    bool connected = false, writing = false, pressed = false;
    std::optional<Action> sending;
    QDeadlineTimer deadline;
    QTimer timer;

public:
    RdpClipboard(const Profile &p, Session &s, QPushButton &b) : Clipboard(p, s, b) {
        connect(&timer, &QTimer::timeout, this, [this] { poll(); });
        connect(board, &QClipboard::dataChanged, this, [this] {
            if (repeatedSelection() || writing) return;
            if (sending && !pressed) finish(false);
            if (!automatic() || !connected) return;
            pending = {};
            last.clear();
            if (receives()) session.withRdp([](auto handle) {
                sheprdr_rdp_set_clipboard_active(handle, false);
                sheprdr_rdp_set_clipboard_active(handle, true);
            });
            pending = local(false);
        });
        poll();
        timer.start(30);
    }

    ~RdpClipboard() override {
        // Switching to View Only can leave the transport connected. Revoke
        // old offers as well as stopping the local paste and clipboard poll.
        session.withRdp([](auto handle) {
            sheprdr_rdp_cancel_paste(handle);
            sheprdr_rdp_set_clipboard_active(handle, false);
        });
    }

    void focus(bool active) override {
        if (selected == active) return;
        selected = active;
        if (!active && sending && *sending != Copy && !pressed) finish(false);
        if (profile.clipboardMode != "focused") return;
        if (!sending) pending = {};
        last.clear();
        session.withRdp([&](auto handle) { sheprdr_rdp_set_clipboard_active(handle, receives()); });
    }

    void broadcast(bool active, bool recipient) override {
        if (sending) finish(false);
        pending = {};
        last.clear();
        selected = recipient;
        paused = active;
        session.withRdp([&](auto handle) { sheprdr_rdp_set_clipboard_active(handle, receives()); });
    }

    void send(Action action) override {
        if (sending || (action != Copy && !selected)) return;
        auto item = local(true);
        if (item.data.isEmpty()) {
            status("No usable copy", connected);
            return;
        }
        pending = std::move(item);
        sending = action;
        pressed = false;
        deadline = QDeadlineTimer(5000);
        status("Sending…", false);
        poll();
    }

private:
    Item local(bool manual) const {
        auto mime = board->mimeData();
        if (!allowed(mime, manual, true)) return {};
        if (mime->hasImage()) return Item::image(board->image());
        if (mime->hasFormat("image/png")) {
            auto bytes = mime->data("image/png");
            if (bytes.size() > maxImage) return {};
            QBuffer buffer(&bytes);
            buffer.open(QIODevice::ReadOnly);
            QImageReader reader(&buffer, "PNG");
            return valid(reader.size()) ? Item::image(reader.read()) : Item{};
        }
        return Item::text(plain(mime));
    }

    void finish(bool success) {
        if (!success) session.withRdp([](auto handle) { sheprdr_rdp_cancel_paste(handle); });
        status(success ? "Copied" : "Copy failed", connected);
        sending.reset();
        if (!pressed) pending = {};
        pressed = false;
    }

    void receive(SheprdrRDPClipboardData packet) {
        std::unique_ptr<uint8_t, decltype(&free)> data(packet.data, free);
        QString text;
        QImage image;
        if (packet.format == SHEPRDR_RDP_CLIPBOARD_TEXT) {
            if (packet.size > size_t(4 * profile.maxBytes + 2)) return;
            text.resize(packet.size / 2 - 1);
            qFromLittleEndian<quint16>(data.get(), text.size(), text.data());
            text.replace("\r\n", "\n");
            if (text.toUtf8().size() > profile.maxBytes) return;
        } else if (packet.format == SHEPRDR_RDP_CLIPBOARD_DIB) {
            image = bitmap(data.get());
        } else if (packet.format == SHEPRDR_RDP_CLIPBOARD_PNG) {
            image = QImage::fromData(data.get(), packet.size, "PNG");
        }
        auto item = text.isEmpty() ? Item::image(image) : Item::text(text);
        if (item.data.isEmpty()) return;
        auto digest = item.digest();
        if (last == digest || explicitCopies.contains(digest)) return;
        explicitCopies.clear();
        pending = {};
        last = digest;
        writing = true;
        if (image.isNull()) board->setText(text);
        else board->setImage(image);
        writing = false;
    }

    void poll() {
        SheprdrRDPClipboardData packet{};
        bool live = false, done = false, failed = false;
        session.withRdp([&](auto handle) {
            live = sheprdr_rdp_clipboard_connected(handle);
            if (!live) return;
            if (!connected) sheprdr_rdp_set_clipboard_active(handle, receives());
            if (!sending && receives()) packet = sheprdr_rdp_take_clipboard(handle);
            if (packet.data) return;
            if (!pending.data.isEmpty() && !pressed) {
                if (!sheprdr_rdp_clipboard_ready(handle)) return;
                bool manual = sending.has_value() || profile.clipboardMode == "mac_to_guest";
                if (!pending.offer(handle, manual)) {
                    failed = true;
                } else {
                    last = pending.digest();
                    if (sending) explicitCopies.insert(last);
                }
                pending = {};
                return;
            }
            if (!sending) return;
            auto result = sheprdr_rdp_paste_result(handle);
            if (result == SHEPRDR_PASTE_FAILED) failed = true;
            if (result != SHEPRDR_PASTE_ACCEPTED) return;
            if (*sending != Copy && !pressed) {
                pressed = selected && sheprdr_rdp_paste_keys(handle, *sending == Terminal);
                if (!pressed) failed = true;
            }
            done = sheprdr_rdp_paste_data_sent(handle);
        });
        if (connected != live) {
            connected = live;
            if (!live) pending = {};
            status(live ? "Clipboard" : "No clipboard", live && !sending);
        }
        if (packet.data) receive(packet);
        if (sending && (failed || done || deadline.hasExpired())) finish(done && !failed);
    }
};
}

Clipboard *Clipboard::rdp(const Profile &p, Session &s, QPushButton &b) {
    return new RdpClipboard(p, s, b);
}
