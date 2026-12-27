#include <libsecret/secret.h>
#include "credentials.h"
#include <QTest>

static bool locked = false;

// Dismissing the unlock dialog can leave a matching item and no GError.
extern "C" gchar *__wrap_secret_password_lookup_sync(const SecretSchema *, GCancellable *,
                                                      GError **, ...) {
    return nullptr;
}

extern "C" GList *__wrap_secret_password_search_sync(const SecretSchema *, SecretSearchFlags,
                                                      GCancellable *, GError **, ...) {
    if (!locked) return nullptr;
    return g_list_append(nullptr, g_object_new(G_TYPE_OBJECT, nullptr));
}

class KeyringTest : public QObject {
    Q_OBJECT
private slots:
    void dismissedUnlockDoesNotBecomeFirstUse() {
        auto store = systemCredentials();
        QVERIFY(store->read("guest", {}).isNull());
        locked = true;
        QVERIFY_EXCEPTION_THROWN(store->read("guest", {}), QString);
    }
};
QTEST_GUILESS_MAIN(KeyringTest)
#include "keyring_test.moc"
