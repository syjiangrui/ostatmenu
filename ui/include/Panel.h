#pragma once
#include <stddef.h>
#include <stdint.h>

#define OM_ABI 4
#define OM_WIDTH 368
#define OM_HEIGHT 580

typedef struct OMPanel OMPanel;
// A negative value means no sample. CPU and memory values are fractions and traffic is in B/s.
typedef struct {
    double age, user, system, down, up, memory;
    uint32_t starts_segment;
} OMPoint;

// Bytes. A zero total marks an absent reading. Pressure uses Dispatch's 1/2/4 levels.
typedef struct {
    uint64_t total, app, wired, compressed;
    int64_t swap_used;
    uint32_t pressure;
} OMMemory;

typedef struct {
    double value; // Memory bytes or % of one logical CPU.
    int32_t pid;
    uint8_t name[128];
} OMProcess;

typedef struct {
    double load, ghz; // Negative means missing, zero GHz means idle.
    uint64_t active_ticks;
    uint32_t kind; // Unknown, efficiency, performance, super.
} OMCore;

typedef struct {
    const OMPoint *points;
    const OMCore *cores;
    const char *interface_name;
    const OMProcess *processes;
    OMMemory memory;
    uint32_t process_count, readable;
    int32_t process_total; // -1 while the detail view is loading.
    uint32_t count, core_count, interface_bytes, window_seconds, paused, page, light;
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
enum { OM_NONE, OM_MINUTE, OM_FIVE, OM_MENU, OM_INTERFACES, OM_PAUSE, OM_INSPECT, OM_MEMORY, OM_CPU, OM_BACK };
int32_t om_action(float x, float y, uint32_t page);
