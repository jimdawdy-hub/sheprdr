#include <QApplication>
#include <QPainter>
#include <QClipboard>
#include <QFile>
#include <QCryptographicHash>
#include <QUuid>
#include <QTimer>
#include <QSocketNotifier>
#include <QMimeData>
#include <QWidget>

class Pattern : public QWidget {
public:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.fillRect(rect(), QColor("#2060c0"));
        painter.fillRect((frame++ * 8) % width(), height() / 3, 160, 180, Qt::yellow);
    }
    int frame = 0;
};

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    if (app.arguments().contains("--read-image")) {
        if (!QFile::exists("/run/sheprdr-test") || app.platformName() != "wayland") return 1;
        QWidget window;
        QTimer::singleShot(2000, &app, [&] { app.exit(2); });
        QObject::connect(&app, &QApplication::focusWindowChanged, &window, [&](QWindow *active) {
            if (!active) return;
            QTimer::singleShot(100, &window, [&] {
                auto mime = app.clipboard()->mimeData();
                if (!mime || !mime->hasFormat("image/png")) return app.exit(3);
                auto image = QImage::fromData(mime->data("image/png"), "PNG");
                app.exit(image.size() == QSize(3, 2) && image.pixelColor(0, 0) == Qt::green ? 0 : 4);
            });
        });
        window.show();
        return app.exec();
    }
    if (app.arguments().contains("--external-selection")) {
        if (!QFile::exists("/run/sheprdr-test") || app.platformName() != "wayland") return 1;
        QWidget window;
        app.setQuitOnLastWindowClosed(false);
        QObject::connect(&app, &QApplication::focusWindowChanged, &window, [&](QWindow *active) {
            if (!active) return;
            app.clipboard()->setText(QUuid::createUuid().toString());
            puts("ready");
            fflush(stdout);
        });
        QSocketNotifier done(0, QSocketNotifier::Read);
        QObject::connect(&done, &QSocketNotifier::activated, &window, [&] {
            done.setEnabled(false);
            window.hide();
        });
        window.show();
        return app.exec();
    }
    if (app.arguments().contains("--clipboard")) {
        if (!QFile::exists("/run/sheprdr-test") || qgetenv("DISPLAY") != ":72") return 1;
        auto board = app.clipboard();
        if (app.arguments().contains("--copy")) board->setText(QUuid::createUuid().toString());
        auto hash = QCryptographicHash::hash(board->text().toUtf8(), QCryptographicHash::Sha256);
        fwrite(hash.constData(), 1, hash.size(), stdout);
        fflush(stdout);
        if (!app.arguments().contains("--copy")) return 0;
        // Losing the selection means a return offer replaced the original guest data.
        QObject::connect(board, &QClipboard::dataChanged, &app, [&] {
            if (!board->ownsClipboard()) app.exit(2);
        });
        QTimer::singleShot(5000, &app, &QApplication::quit);
        return app.exec();
    }
    Pattern window;
    window.resize(1280, 720);
    window.show();
    QTimer timer;
    QObject::connect(&timer, &QTimer::timeout, &window, [&] { window.update(); });
    timer.start(33);
    return app.exec();
}
