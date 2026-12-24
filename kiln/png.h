#pragma once
#include <stdbool.h>
#include <stdint.h>

// Writes `path` whole or not at all, readable only by its owner. `note` is text inside the file, or NULL.
bool png_write(const char *path, const uint8_t *rgb, uint32_t width, uint32_t height, const char *note);
