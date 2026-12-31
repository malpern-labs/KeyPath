#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "fixture_wifi_model.h"
#include "fixture_recovery.h"

int main(void) {
    fixture_wifi_model_t m;
    fixture_wifi_model_init(&m);
    for (unsigned n = 0; n < 1000; ++n) {
        fixture_wifi_model_note_disconnect(&m, 4, 2);
        unsigned expected = n < 5 ? (1u << n) : 30u;
        assert(fixture_wifi_retry_seconds(&m) == expected);
        assert(m.profile_index == ((n + 1) / 2) % 4);
    }
    fixture_wifi_model_note_connected(&m);
    assert(fixture_wifi_retry_seconds(&m) == 0);
    fixture_line_t line = {0};
    const char *result = NULL;
    for (int i = 0; i < 300; i++) assert(!fixture_line_push(&line, 'a'));
    assert(!fixture_line_push(&line, '\n'));
    const char *bad = "hello\0trailing\n";
    for (int i = 0; i < 15; i++) assert(!fixture_line_push(&line, bad[i]));
    for (const char *p = "hello\r\n"; *p; ++p) result = fixture_line_push(&line, *p);
    assert(result && !strcmp(result, "hello"));
    assert(fixture_usb_command("status") == USB_STATUS);
    assert(fixture_usb_command("reconnect") == USB_RECONNECT);
    assert(fixture_usb_command("start") == USB_INVALID);
    assert(fixture_usb_command("reconnect ") == USB_INVALID);
    puts("recovery model passed");
}
