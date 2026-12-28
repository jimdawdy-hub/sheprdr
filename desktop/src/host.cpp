#include "host.h"
#include "host_settings.h"
#include <QApplication>
#include <QDeadlineTimer>
#include <QDropEvent>
#include <QFileDialog>
#include <QFutureWatcher>
#include <QMenu>
#include <QMessageBox>
#include <QMimeData>
#include <QPointer>
#include <QProcess>
#include <QPromise>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThreadPool>
#include <QTimer>
#include <QUdpSocket>
#include <QUuid>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

QByteArray HostTools::wakePacket(QString mac) {
    auto bytes = wakeAddress(mac);
    if (bytes.isEmpty()) return {};
    return QByteArray(6, char(0xff)) + bytes.repeated(16);
}

QString HostTools::usage(const QByteArray &data) {
    auto lines = data.split('\n');
    if (lines.size() < 4) return {};
    auto a = lines[0].simplified().split(' '), b = lines[1].simplified().split(' ');
    if (a.size() < 9 || b.size() < 9 || a[0] != "cpu" || b[0] != "cpu") return {};
    double elapsed = 0, idle = 0;
    for (int i = 1; i <= 8; ++i) {
        bool okA, okB;
        auto before = a[i].toULongLong(&okA), after = b[i].toULongLong(&okB);
        if (!okA || !okB || after < before) return {};
        elapsed += after - before;
        if (i == 4 || i == 5) idle += after - before;
    }
    auto memory = [](QByteArray line, QByteArray name) -> qint64 {
        auto fields = line.simplified().split(' ');
        if (fields.size() != 3 || fields[0] != name || fields[2] != "kB") return -1;
        bool ok;
        auto n = fields[1].toLongLong(&ok);
        return ok ? n : -1;
    };
    auto total = memory(lines[2], "MemTotal:"), free = memory(lines[3], "MemAvailable:");
    if (elapsed <= 0 || total < 1024 || free < 0 || free > total) return {};
    auto result = QString("CPU %1%  RAM %2/%3 MiB")
        .arg(qRound(100 * (1 - idle / elapsed))).arg((total - free) / 1024).arg(total / 1024);
    if (lines.size() > 4) {
        auto gpu = lines[4].split(',');
        if (gpu.size() == 4) {
            bool loadOk, tempOk, usedOk, sizeOk;
            int load = gpu[0].toInt(&loadOk), temp = gpu[1].toInt(&tempOk);
            int used = gpu[2].toInt(&usedOk), size = gpu[3].toInt(&sizeOk);
            if (loadOk && load >= 0 && load <= 100) result += QString("  GPU %1%").arg(load);
            if (tempOk && temp >= 0 && temp <= 200) result += QString("  %1°C").arg(temp);
            if (usedOk && sizeOk && used >= 0 && used <= size && size > 0)
                result += QString("  VRAM %1/%2 MiB").arg(used).arg(size);
        }
    }
    return result;
}

namespace {
using Job = QPromise<QString>;

const QStringList options{
    "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ControlMaster=no",
    "-o", "ControlPath=none", "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no",
    "-o", "ForwardX11=no", "-o", "PermitLocalCommand=no", "-o", "ConnectTimeout=5",
    "-o", "ConnectionAttempts=1", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"
};

// Only caller-owned values and a cancellation token cross to the worker.
QByteArray run(Job &job, const QString &program, QStringList args, int seconds, QByteArray batch = {}) {
    if (job.isCanceled()) throw QString("Cancelled");
    QProcess child;
    child.setStandardErrorFile(QProcess::nullDevice());
    child.start(program, args);
    if (!child.waitForStarted(3000)) throw QString("Check OpenSSH installation");
    if (!batch.isEmpty()) child.write(batch);
    child.closeWriteChannel();
    QDeadlineTimer deadline(seconds * 1000);
    while (child.state() != QProcess::NotRunning && !child.waitForFinished(100)) {
        if (job.isCanceled() || deadline.hasExpired() || child.bytesAvailable() > 16384) {
            child.kill();
            child.waitForFinished(1000);
            throw QString("Host operation stopped");
        }
    }
    if (child.exitStatus() != QProcess::NormalExit || child.exitCode() || child.bytesAvailable() > 16384)
        throw QString("Check SSH trust, login and permissions");
    return child.readAllStandardOutput();
}

struct File {
    QString path, name;
    dev_t device;
    ino_t inode;
};

QList<File> selectedFiles(const QList<QUrl> &urls) {
    QSet<QString> names;
    QList<File> files;
    static const QRegularExpression controls(R"([\p{Cc}\p{Cf}])");
    for (const auto &url : urls) {
        auto path = url.toLocalFile();
        auto name = QFileInfo(path).fileName();
        auto key = name.normalized(QString::NormalizationForm_C).toCaseFolded();
        struct stat info{};
        if (!url.isLocalFile() || !url.host().isEmpty() || !path.startsWith('/') ||
            controls.match(path).hasMatch() || names.contains(key) ||
            lstat(QFile::encodeName(path), &info) || !S_ISREG(info.st_mode) || access(QFile::encodeName(path), R_OK))
            return {};
        names.insert(key);
        files.append({path, name, info.st_dev, info.st_ino});
    }
    return files;
}

QByteArray quoted(QString value) {
    return '"' + value.replace("\\", "\\\\").replace("\"", "\\\"").toUtf8() + '"';
}

void transfer(Job &job, const File &file, const QString &sftp, const Profile &profile) {
    // The default temporary filesystem can be RAM-backed. Keep large
    // private copies in the user's cache and remove each after transfer.
    auto cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (cache.isEmpty() || !QDir().mkpath(cache)) throw QString("Cannot create upload cache");
    QTemporaryDir folder(cache + "/upload-XXXXXX");
    QFile snapshot(folder.filePath("source")), source;
    int fd = open(QFile::encodeName(file.path), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) throw QString("File unavailable");
    if (!source.open(fd, QIODevice::ReadOnly, QFileDevice::AutoCloseHandle)) {
        close(fd);
        throw QString("File unavailable");
    }
    struct stat info{};
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_dev != file.device || info.st_ino != file.inode)
        throw QString("File changed. Select it again.");
    if (!folder.isValid() || snapshot.fileName().contains(QRegularExpression(R"([\p{Cc}\p{Cf}])")) ||
        !snapshot.open(QIODevice::WriteOnly | QIODevice::NewOnly, QFile::ReadOwner | QFile::WriteOwner))
        throw QString("Cannot stage upload");
    QByteArray buffer(256 * 1024, Qt::Uninitialized);
    while (!job.isCanceled()) {
        auto n = source.read(buffer.data(), buffer.size());
        if (n == 0) break;
        if (n < 0 || snapshot.write(buffer.data(), n) != n) throw QString("Cannot copy file");
    }
    if (!snapshot.flush()) throw QString("Cannot finish file");
    snapshot.close();
    auto directory = profile.uploadDirectory.toUtf8();
    if (directory.startsWith("~/")) directory[0] = '.';
    auto part = ".sheprdr-" + QUuid::createUuid().toByteArray(QUuid::WithoutBraces) + ".part";
    auto batch = "@cd " + directory + "\n@put " + quoted(snapshot.fileName()) + " " + part +
                 "\n@rename " + part + " " + quoted("./" + file.name) + "\n";
    run(job, sftp, QStringList{"-q", "-b", "-"} + options + QStringList{"--", profile.sshTarget}, 1800, batch);
}
}

struct HostTools::State {
    HostTools &button;
    Profile profile;
    QPointer<QWidget> screen;
    QString ssh, sftp;
    QAction *restart = nullptr, *upload = nullptr, *metrics = nullptr;
    QFutureWatcher<QString> action, usage;
    QPointer<QMessageBox> prompt;
    bool busy = false, uploading = false;

    State(HostTools &button, const Profile &p, QWidget *screen, QString ssh, QString sftp)
        : button(button), profile(p), screen(screen), ssh(std::move(ssh)), sftp(std::move(sftp)) {}

    ~State() {
        action.cancel();
        usage.cancel();
    }

    bool connected() const { return screen && !screen->isHidden() && screen->isEnabled(); }

    void enable(bool enabled) {
        busy = !enabled;
        if (enabled) uploading = false;
        restart->setEnabled(enabled);
        upload->setEnabled(enabled && connected());
    }

    void confirm(const QString &message, std::function<void()> start) {
        if (busy) return;
        enable(false);
        prompt = new QMessageBox(QMessageBox::Warning, "Confirm host action", message,
                                 QMessageBox::Yes | QMessageBox::Cancel, &button);
        prompt->setTextFormat(Qt::PlainText);
        prompt->setDefaultButton(QMessageBox::Cancel);
        prompt->setAttribute(Qt::WA_DeleteOnClose);
        QObject::connect(prompt, &QMessageBox::finished, &button, [this, start](int answer) {
            prompt = nullptr;
            if (answer == QMessageBox::Yes) start();
            else enable(true);
        });
        prompt->open();
    }

    void start(QFutureWatcher<QString> &watcher, std::function<void(Job &)> work) {
        auto job = std::make_shared<Job>();
        job->start();
        watcher.setFuture(job->future());
        QThreadPool::globalInstance()->start([job, work] {
            try { work(*job); }
            catch (const QString &error) { job->addResult(error); }
            job->finish();
        });
    }

    void restartService() {
        auto service = profile.app.isEmpty() ? "Linux xrdp" : "Sunshine user service";
        confirm(QString("Restart %1 on %2?\nOther users can be disconnected.").arg(service, profile.sshTarget),
                [this] {
            button.setText("Restarting…");
            start(action, [p = profile, path = ssh](Job &job) {
                auto command = p.app.isEmpty() ? "sudo -n systemctl restart xrdp" : "systemctl --user restart sunshine";
                run(job, path, QStringList{"-T", "-n"} + options + QStringList{"--", p.sshTarget, command}, 15);
                job.addResult("Restarted");
            });
        });
    }
};

HostTools::~HostTools() = default;

HostTools::HostTools(const Profile &p, QWidget *tile, QWidget *screen, QString ssh, QString sftp)
    : QToolButton(tile), state(std::make_unique<State>(*this, p, screen, ssh, sftp)) {
    setObjectName("hostTools");
    setText("Host");
    setPopupMode(InstantPopup);
    setFocusPolicy(Qt::NoFocus);
    auto actions = new QMenu(this);
    setMenu(actions);
    if (!p.wakeMac.isEmpty()) {
        auto wake = actions->addAction("Wake-on-LAN", this, [this] {
            auto packet = wakePacket(state->profile.wakeMac);
            QUdpSocket socket;
            bool sent = !packet.isEmpty() && socket.writeDatagram(packet, QHostAddress::Broadcast, 9) == packet.size();
            setText(sent ? "Wake sent" : "Wake failed");
        });
        wake->setObjectName("wake");
    }
    if (p.sshTarget.isEmpty()) return;
    auto &s = *state;
    s.restart = actions->addAction("Restart Remote Desktop Service…", this, [this] { state->restartService(); });
    s.restart->setObjectName("restartService");
    s.upload = actions->addAction("Upload Files…", this, [this] {
        auto picker = new QFileDialog(this, "Upload files");
        picker->setFileMode(QFileDialog::ExistingFiles);
        picker->setAttribute(Qt::WA_DeleteOnClose);
        connect(picker, &QFileDialog::accepted, this, [this, picker] { upload(picker->selectedUrls()); });
        picker->open();
    });
    s.upload->setObjectName("upload");
    connect(actions, &QMenu::aboutToShow, this, [this] {
        state->upload->setEnabled(!state->busy && state->connected());
    });
    tile->setAcceptDrops(true);
    tile->installEventFilter(this);
    screen->installEventFilter(this);
    connect(&s.action, &QFutureWatcher<QString>::resultReadyAt, this, [this](int index) {
        auto result = state->action.resultAt(index);
        setToolTip(result);
        setText(result.size() > 21 ? "Host error" : result);
    });
    connect(&s.action, &QFutureWatcher<QString>::finished, this, [this] {
        if (state->action.isCanceled()) setText("Cancelled");
        state->enable(true);
    });
    if (!p.telemetry) return;
    s.metrics = actions->addAction("Waiting for usage");
    s.metrics->setEnabled(false);
    connect(&s.usage, &QFutureWatcher<QString>::resultReadyAt, this, [this](int index) {
        auto result = state->usage.resultAt(index);
        state->metrics->setText(result);
        if (!state->busy) {
            setToolTip(result);
            setText(result.startsWith("CPU ") ? result.section("  ", 0, 0) : "Host");
        }
    });
    auto timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &HostTools::sample);
    timer->start(10000);
}

void HostTools::sample() {
    auto &s = *state;
    if (!s.metrics || !s.screen || s.usage.isRunning() || !s.screen->isVisible() ||
        s.screen->visibleRegion().isEmpty() || window()->isMinimized()) return;
    s.start(s.usage, [path = s.ssh, target = s.profile.sshTarget](Job &job) {
        const QString command = "head -n 1 /proc/stat; sleep 0.25; head -n 1 /proc/stat; "
            "grep -E '^(MemTotal|MemAvailable):' /proc/meminfo; "
            "nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total "
            "--format=csv,noheader,nounits 2>/dev/null | head -n 1";
        auto data = run(job, path, QStringList{"-T", "-n"} + options + QStringList{"--", target, command}, 8);
        auto result = usage(data);
        job.addResult(result.isEmpty() ? QString("Stats unavailable") : result);
    });
}

void HostTools::upload(const QList<QUrl> &urls) {
    auto &s = *state;
    if (s.busy || !s.upload || !s.connected()) return;
    auto files = selectedFiles(urls);
    if (files.isEmpty()) {
        setText("Check files");
        setToolTip("Choose readable regular files with unique names. Links and folders are unsupported.");
        return;
    }
    s.confirm(QString("Upload %1 file(s) to %2 in %3?\nExisting files with the same names may be replaced.")
                  .arg(files.size()).arg(s.profile.sshTarget, s.profile.uploadDirectory), [this, files] {
        if (!state->connected()) return state->enable(true);
        state->uploading = true;
        setText("Uploading…");
        state->start(state->action, [files, path = state->sftp, p = state->profile](Job &job) {
            int count = 0;
            for (const auto &file : files) {
                if (job.isCanceled()) return;
                transfer(job, file, path, p);
                job.addResult(QString("Uploaded %1/%2").arg(++count).arg(files.size()));
            }
        });
    });
}

bool HostTools::eventFilter(QObject *object, QEvent *event) {
    if (object == state->screen) {
        if (event->type() == QEvent::Show) QTimer::singleShot(0, this, &HostTools::sample);
        if (event->type() == QEvent::Hide) {
            state->usage.cancel();
            if (state->screen->isHidden()) {
                if (state->prompt) state->prompt->reject();
                // A successful service restart can hide its own screen
                // before SSH reports the outcome. Only cancel file transfers.
                if (state->uploading) state->action.cancel();
            }
        }
    } else if (event->type() == QEvent::DragEnter || event->type() == QEvent::Drop) {
        auto drop = static_cast<QDropEvent *>(event);
        if (!drop->mimeData()->hasUrls() || state->busy || !state->connected() ||
            !(drop->possibleActions() & Qt::CopyAction)) return false;
        drop->setDropAction(Qt::CopyAction);
        drop->accept();
        if (event->type() == QEvent::Drop) upload(drop->mimeData()->urls());
        return true;
    }
    return QToolButton::eventFilter(object, event);
}
