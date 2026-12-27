#include <QApplication>
#include <QPainter>
#include <QTimer>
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
    Pattern window;
    window.resize(1280, 720);
    window.show();
    QTimer timer;
    QObject::connect(&timer, &QTimer::timeout, &window, [&] { window.update(); });
    timer.start(33);
    return app.exec();
}
