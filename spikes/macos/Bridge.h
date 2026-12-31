#pragma once
#include <stddef.h>
#include <stdint.h>

// Temporary ABI for a fixed-size feasibility check. Percent values are 0…100.
// Negative GPU or throughput means the corresponding service was unavailable.
typedef struct {
    double user, system, gpu, wiredGiB, compressedGiB, availableGB, readMBs, writeMBs;
} Reading;

typedef struct Panel Panel;
Panel *panel_create(float scale);
void panel_destroy(Panel *panel);
// Returns borrowed 0xAARRGGBB pixels, valid until the next call or destruction.
// event = 0 (sample), 1 (press), 2 (release). Coordinates in points from top left.
const uint32_t *panel_frame(Panel *panel, const Reading *samples, size_t count,
                            int event, float x, float y, int *showSystem);
