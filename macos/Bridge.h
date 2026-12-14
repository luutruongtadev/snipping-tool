#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct SnipDocument SnipDocument;
typedef struct { double x, y; } SnipPoint;
typedef struct { uint8_t *bytes; size_t len; } SnipBuffer;

SnipDocument *snip_new(uint32_t width, uint32_t height, const uint8_t *rgba);
void snip_free(SnipDocument *doc);
SnipBuffer snip_render(const SnipDocument *doc, uint32_t *width, uint32_t *height);
SnipBuffer snip_png(const SnipDocument *doc);
void snip_buffer_free(SnipBuffer buffer);
void snip_stroke(SnipDocument *doc, const SnipPoint *points, size_t count,
                 double radius, uint32_t rgb, bool highlight);
bool snip_crop(SnipDocument *doc, uint32_t x, uint32_t y, uint32_t width, uint32_t height);
bool snip_has_edits(const SnipDocument *doc);
bool snip_undo(SnipDocument *doc);
bool snip_can_redo(const SnipDocument *doc);
bool snip_redo(SnipDocument *doc);
bool snip_overlay(SnipDocument *doc, uint32_t x, uint32_t y, uint32_t width,
                  uint32_t height, const uint8_t *premultiplied_rgba);
void snip_run_app(const uint8_t *icon_bytes, size_t icon_len);
