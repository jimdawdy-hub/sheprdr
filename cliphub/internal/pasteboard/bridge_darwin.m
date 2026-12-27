#import <AppKit/AppKit.h>
#include "bridge.h"
#include <stdlib.h>
#include <string.h>

void *sheprdr_pasteboard_open(const char *name) {
    @autoreleasepool {
        NSPasteboard *board = name == NULL ? [NSPasteboard generalPasteboard] :
            [NSPasteboard pasteboardWithName:[NSString stringWithUTF8String:name]];
        return [board retain];
    }
}

void sheprdr_pasteboard_close(void *handle, bool named) {
    @autoreleasepool {
        NSPasteboard *board = handle;
        if (named) [board releaseGlobally];
        [board release];
    }
}

int64_t sheprdr_pasteboard_revision(void *handle) {
    @autoreleasepool {
        return [(NSPasteboard *)handle changeCount];
    }
}

bool sheprdr_pasteboard_read(void *handle, size_t max_bytes, bool explicit_send, SheprdrPasteboardSample *sample) {
    @autoreleasepool {
        NSPasteboard *board = handle;
        for (int attempt = 0; attempt < 3; attempt++) {
            const NSInteger revision = [board changeCount];
            if (revision < 0) return false;
            NSArray *types = [board types];
            BOOL skip = [types containsObject:NSPasteboardTypeFileURL] ||
                (!explicit_send && ([types containsObject:@"org.nspasteboard.ConcealedType"] ||
                                    [types containsObject:@"org.nspasteboard.TransientType"]));
            NSString *text = skip ? nil : [board stringForType:NSPasteboardTypeString];
            NSData *data = nil;
            if (text != nil && [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= max_bytes) {
                data = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
            }
            if ([board changeCount] != revision) continue;
            *sample = (SheprdrPasteboardSample){.revision = revision};
            if (data == nil || [data length] > max_bytes) return true;
            sample->length = [data length];
            sample->plain_text = true;
            if (sample->length != 0) {
                sample->text = malloc(sample->length);
                if (sample->text == NULL) return false;
                memcpy(sample->text, [data bytes], sample->length);
            }
            return true;
        }
        return false;
    }
}

int sheprdr_pasteboard_write(void *handle, int64_t expected, const char *text, size_t length, int64_t *revision) {
    @autoreleasepool {
        NSPasteboard *board = handle;
        NSString *value = [[[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding] autorelease];
        if (value == nil) return -1;
        if ([board changeCount] != expected) return 0;
        const NSInteger change = [board clearContents];
        if (change < 0) return -1;
        if ([board changeCount] != change) return 0;
        if (![board setString:value forType:NSPasteboardTypeString]) return -1;
        *revision = change;
        return 1;
    }
}
