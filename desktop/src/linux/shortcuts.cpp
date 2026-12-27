#include "shortcuts.h"
#include "shortcuts-inhibit.h"
#include <QGuiApplication>
#include <QPointer>
#include <QWindow>
#include <qpa/qplatformnativeinterface.h>
#include <wayland-client.h>

namespace {
class WaylandCapture final : public ShortcutCapture {
    using Manager = zwp_keyboard_shortcuts_inhibit_manager_v1;
    using Inhibitor = zwp_keyboard_shortcuts_inhibitor_v1;
    using Wayland = QNativeInterface::QWaylandApplication;
public:
    WaylandCapture(Wayland *wayland, std::function<void(bool)> notify)
        : app(wayland), changed(std::move(notify)), registry(wl_display_get_registry(app->display())) {
        static const wl_registry_listener listener = {
            [](void *data, wl_registry *registry, uint32_t name, const char *interface, uint32_t) {
                auto self = static_cast<WaylandCapture *>(data);
                const auto &protocol = zwp_keyboard_shortcuts_inhibit_manager_v1_interface;
                if (self->manager || qstrcmp(interface, protocol.name)) return;
                self->global = name;
                self->manager = static_cast<Manager *>(wl_registry_bind(registry, name, &protocol, 1));
                self->request();
            },
            [](void *data, wl_registry *, uint32_t name) {
                auto self = static_cast<WaylandCapture *>(data);
                if (!self->manager || self->global != name) return;
                self->release();
                self->changed(false);
            }
        };
        wl_registry_add_listener(registry, &listener, this);
    }

    ~WaylandCapture() override {
        release();
        wl_registry_destroy(registry);
    }

    void select(QWindow *window) override {
        if (inhibitor) zwp_keyboard_shortcuts_inhibitor_v1_destroy(std::exchange(inhibitor, nullptr));
        target = window;
        request();
    }

private:
    void release() {
        if (manager) zwp_keyboard_shortcuts_inhibit_manager_v1_destroy(std::exchange(manager, nullptr));
        select(nullptr);
    }

    void request() {
        if (!manager || !target || !app->seat()) return;
        // The top-level window supplies the shared Wayland surface for both tiles.
        auto native = QGuiApplication::platformNativeInterface();
        auto surface = static_cast<wl_surface *>(native->nativeResourceForWindow("surface", target));
        if (!surface) return;
        inhibitor = zwp_keyboard_shortcuts_inhibit_manager_v1_inhibit_shortcuts(manager, surface, app->seat());
        static const zwp_keyboard_shortcuts_inhibitor_v1_listener listener = {
            [](void *data, Inhibitor *) { static_cast<WaylandCapture *>(data)->changed(true); },
            [](void *data, Inhibitor *) { static_cast<WaylandCapture *>(data)->changed(false); }
        };
        zwp_keyboard_shortcuts_inhibitor_v1_add_listener(inhibitor, &listener, this);
    }

    Wayland *app;
    std::function<void(bool)> changed;
    wl_registry *registry;
    QPointer<QWindow> target;
    uint32_t global = 0;
    Manager *manager = nullptr;
    Inhibitor *inhibitor = nullptr;
};
}

std::unique_ptr<ShortcutCapture> createCapture(std::function<void(bool)> changed) {
    auto app = qGuiApp->nativeInterface<QNativeInterface::QWaylandApplication>();
    if (!app) return {};
    return std::make_unique<WaylandCapture>(app, std::move(changed));
}
