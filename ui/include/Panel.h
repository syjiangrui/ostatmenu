#pragma once
#include <stddef.h>
#include <stdint.h>

#define OM_ABI 2
#define OM_WIDTH 344
#define OM_HEIGHT 396

typedef struct OMPanel OMPanel;
// A negative value means no sample. CPU values are fractions and traffic is in B/s.
typedef struct {
    double age, user, system, down, up;
} OMPoint;

typedef struct {
    const OMPoint *points;
    const double *cores;
    const char *interface_name;
    // ABI 2 keeps the unused interval slot. Pass 1 for older renderers.
    uint32_t count, core_count, interface_bytes, window_seconds, paused, interval, light;
    float hover_x, hover_y;
} OMInput;

typedef struct {
    const uint32_t *pixels;
    uint32_t width, height, changed;
} OMFrame;

OMPanel *om_create(uint32_t abi, size_t input_size, size_t point_size, size_t frame_size, uint32_t scale);
void om_destroy(OMPanel *panel);
// Main thread only. Inputs are borrowed during the call. Copy returned BGRA pixels before the next call.
int32_t om_render(OMPanel *panel, const OMInput *input, OMFrame *frame);
// Hit-test in the same logical coordinates as the CPUI canvas.
enum { OM_NONE, OM_MINUTE, OM_FIVE, OM_MENU, OM_INTERFACES, OM_PAUSE, OM_INSPECT };
int32_t om_action(float x, float y);
