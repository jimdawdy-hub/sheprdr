#ifndef SHEPRDR_PASTEBOARD_H
#define SHEPRDR_PASTEBOARD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    int64_t revision;
    char *text;
    size_t length;
    bool plain_text;
} SheprdrPasteboardSample;

void *sheprdr_pasteboard_open(const char *name);
void sheprdr_pasteboard_close(void *handle, bool named);
int64_t sheprdr_pasteboard_revision(void *handle);
bool sheprdr_pasteboard_read(void *handle, size_t max_bytes, bool explicit_send, SheprdrPasteboardSample *sample);
int sheprdr_pasteboard_write(void *handle, int64_t expected, const char *text, size_t length, int64_t *revision);

#endif
