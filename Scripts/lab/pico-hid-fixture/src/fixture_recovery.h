#ifndef KEYPATH_FIXTURE_RECOVERY_H
#define KEYPATH_FIXTURE_RECOVERY_H
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

typedef struct {
    char bytes[112];
    size_t used;
    bool discard;
} fixture_line_t;

/* Discard an entire malformed line, never parse its suffix as a command. */
static inline const char *fixture_line_push(fixture_line_t *line, unsigned char byte) {
    if (byte == '\n') {
        bool valid = line->used != 0 && !line->discard;
        if (valid && line->bytes[line->used - 1] == '\r') --line->used;
        line->bytes[line->used] = 0;
        line->used = 0;
        line->discard = false;
        return valid ? line->bytes : NULL;
    }
    if (line->used + 1 >= sizeof(line->bytes) || byte > 126 || (byte < 32 && byte != '\r')) {
        line->discard = true;
    } else if (!line->discard) {
        line->bytes[line->used++] = (char)byte;
    }
    return NULL;
}

typedef enum { USB_INVALID, USB_STATUS, USB_RECONNECT } fixture_usb_command_t;
static inline fixture_usb_command_t fixture_usb_command(const char *verb) {
    if (!strcmp(verb, "status")) return USB_STATUS;
    if (!strcmp(verb, "reconnect")) return USB_RECONNECT;
    return USB_INVALID;
}
#endif
