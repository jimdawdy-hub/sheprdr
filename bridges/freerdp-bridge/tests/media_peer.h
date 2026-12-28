// Drive the pinned DVC plugin with an in-memory guest. Only the transport is fake.
#ifndef SHEPRDR_MEDIA_PEER_H
#define SHEPRDR_MEDIA_PEER_H

#undef NDEBUG
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include <freerdp/client/channels.h>
#include <freerdp/dvc.h>
#include <freerdp/freerdp.h>
#include <winpr/cast.h>
#include <winpr/stream.h>

typedef struct {
    IDRDYNVC_ENTRY_POINTS entries;
    ADDIN_ARGV args;
    IWTSPlugin *plugin;
    rdpContext *context;
} Peer;

typedef struct PeerListener {
    IWTSVirtualChannelManager manager;
    IWTSListener listener;
    IWTSListenerCallback *incoming;
    const char *expected_name;
    struct PeerListener *next;
} PeerListener;

typedef struct {
    IWTSVirtualChannel channel;
    IWTSVirtualChannelCallback *callback;
    unsigned writes;
    BYTE *data;
    size_t size;
} PeerChannel;

static UINT peer_register(IDRDYNVC_ENTRY_POINTS *entries, const char *name, IWTSPlugin *plugin) {
    Peer *peer = (Peer *)entries;
    assert(!peer->plugin && !strcmp(name, peer->args.argv[0]));
    peer->plugin = plugin;
    return CHANNEL_RC_OK;
}

static IWTSPlugin *peer_get(IDRDYNVC_ENTRY_POINTS *entries, const char *name) {
    Peer *peer = (Peer *)entries;
    assert(!strcmp(name, peer->args.argv[0]));
    return peer->plugin;
}

static const ADDIN_ARGV *peer_args(IDRDYNVC_ENTRY_POINTS *entries) {
    return &((Peer *)entries)->args;
}

static rdpContext *peer_context(IDRDYNVC_ENTRY_POINTS *entries) {
    return ((Peer *)entries)->context;
}

static void peer_load(Peer *peer, PDVC_PLUGIN_ENTRY load, int argc, char **argv) {
    peer->args = (ADDIN_ARGV){.argc = argc, .argv = argv};
    peer->entries = (IDRDYNVC_ENTRY_POINTS){.RegisterPlugin = peer_register, .GetPlugin = peer_get,
        .GetPluginData = peer_args, .GetRdpContext = peer_context};
    assert(load && load(&peer->entries) == CHANNEL_RC_OK && peer->plugin);
}

static UINT peer_listen(IWTSVirtualChannelManager *manager, const char *name, ULONG flags,
                        IWTSListenerCallback *callback, IWTSListener **listener) {
    PeerListener *pending = (PeerListener *)manager;
    (void)flags;
    if (pending->incoming) pending = pending->next;
    assert(pending && !pending->incoming && !strcmp(name, pending->expected_name));
    pending->incoming = callback;
    *listener = &pending->listener;
    return CHANNEL_RC_OK;
}

static UINT peer_write(IWTSVirtualChannel *channel, ULONG size, const BYTE *data, void *reserved) {
    PeerChannel *out = (PeerChannel *)channel;
    (void)reserved;
    out->data = realloc(out->data, size);
    assert(out->data && size);
    memcpy(out->data, data, size);
    out->size = size;
    out->writes++;
    return CHANNEL_RC_OK;
}

static void peer_open(PeerListener *pending, PeerChannel *channel) {
    BOOL accept = TRUE;
    IWTSListenerCallback *incoming = pending->incoming;
    channel->channel.Write = peer_write;
    assert(incoming && incoming->OnNewChannelConnection(incoming, &channel->channel, NULL,
        &accept, &channel->callback) == CHANNEL_RC_OK);
    IWTSVirtualChannelCallback *cb = channel->callback;
    assert(accept && cb && (!cb->OnOpen || cb->OnOpen(cb) == CHANNEL_RC_OK));
}

static UINT peer_send(PeerChannel *channel, BYTE *bytes, size_t size) {
    wStream stream;
    assert(Stream_StaticInit(&stream, bytes, size));
    return channel->callback->OnDataReceived(channel->callback, &stream);
}

static void peer_close(PeerChannel *channel) {
    assert(channel->callback->OnClose(channel->callback) == CHANNEL_RC_OK);
    free(channel->data);
    *channel = (PeerChannel){0};
}
#endif
