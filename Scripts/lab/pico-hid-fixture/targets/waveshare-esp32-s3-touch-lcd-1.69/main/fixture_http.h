#ifndef KEYPATH_ESP32_FIXTURE_HTTP_H
#define KEYPATH_ESP32_FIXTURE_HTTP_H

#include <stdbool.h>

#include "esp_err.h"

#ifdef KEYPATH_QEMU_SMOKE
bool fixture_usb_protocol_smoke(void);
#endif
esp_err_t fixture_network_start(void);
bool fixture_network_control_ready(void);

#endif
