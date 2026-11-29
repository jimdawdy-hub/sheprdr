#ifndef SHEPRDR_WAYLAND_CLIENT_H
#define SHEPRDR_WAYLAND_CLIENT_H

#include <stdbool.h>
#include <stddef.h>

typedef struct ClipClient ClipClient;

ClipClient *clip_open(const char *display, const char *marker, size_t limit, int wake);
void clip_close(ClipClient *client);
int clip_poll(ClipClient *client, int wake, int milliseconds);
int clip_next(ClipClient *client, char **text, size_t *length);
bool clip_pending(ClipClient *client);
bool clip_own(ClipClient *client, const char *text, size_t length);

#endif
