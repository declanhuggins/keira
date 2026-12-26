#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurface.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static const size_t width = 1280;
static const size_t height = 720;

static double monotonic_seconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (double)now.tv_sec + (double)now.tv_nsec / 1e9;
}

static void sleep_until(double deadline) {
    double remaining;
    while ((remaining = deadline - monotonic_seconds()) > 0) {
        struct timespec delay = {(time_t)remaining, (long)((remaining - (time_t)remaining) * 1e9)};
        if (nanosleep(&delay, NULL) != 0 && errno != EINTR) break;
    }
}

static unsigned long parse_number(const char *value, unsigned long maximum) {
    char *end;
    errno = 0;
    unsigned long result = strtoul(value, &end, 10);
    return errno || end == value || *end || !result || result > maximum ? 0 : result;
}

int main(int argc, const char *argv[]) {
    if (argc != 5) {
        fprintf(stderr, "usage: paired_iosurface_capture SURFACE FRAME_COUNT FPS TIMING_JSON\n");
        return 2;
    }
    uint32_t surface_id = (uint32_t)parse_number(argv[1], UINT32_MAX);
    unsigned long frame_count = parse_number(argv[2], 1800);
    unsigned long fps = parse_number(argv[3], 60);
    if (!surface_id || !frame_count || !fps) {
        fprintf(stderr, "invalid surface, frame count, or frame rate\n");
        return 2;
    }

    IOSurfaceRef surface = IOSurfaceLookup(surface_id);
    if (!surface) {
        fprintf(stderr, "could not open the isolated IOSurface\n");
        return 1;
    }
    size_t row_size = width * 4;
    size_t stride = IOSurfaceGetBytesPerRow(surface);
    if (IOSurfaceGetWidth(surface) != width || IOSurfaceGetHeight(surface) != height ||
        IOSurfaceGetPixelFormat(surface) != 0x42475241u || stride < row_size ||
        stride > IOSurfaceGetAllocSize(surface) / height) {
        CFRelease(surface);
        fprintf(stderr, "expected a 1280x720 BGRA IOSurface\n");
        return 1;
    }

    size_t frame_size = row_size * height;
    uint8_t *frame = malloc(frame_size);
    uint8_t *previous_frame = malloc(frame_size);
    if (!frame || !previous_frame) {
        fprintf(stderr, "could not allocate frame buffers\n");
        free(frame);
        free(previous_frame);
        CFRelease(surface);
        return 1;
    }

    unsigned long captured = 0, repeated = 0;
    double peak_late = 0, total_late = 0, first = 0, last = 0;
    double start = monotonic_seconds();
    for (; captured < frame_count; captured++) {
        double target = start + (double)captured / fps;
        sleep_until(target);
        if (IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) != KERN_SUCCESS) {
            fprintf(stderr, "could not lock IOSurface at frame %lu\n", captured);
            break;
        }
        double sampled = monotonic_seconds();
        const uint8_t *base = IOSurfaceGetBaseAddress(surface);
        if (base) {
            for (size_t row = 0; row < height; row++) {
                memcpy(frame + row * row_size, base + row * stride, row_size);
            }
        }
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
        if (!base || fwrite(frame, frame_size, 1, stdout) != 1) {
            fprintf(stderr, "could not write frame %lu\n", captured);
            break;
        }
        double lateness = sampled - target;
        if (!captured) first = sampled;
        last = sampled;
        if (lateness > peak_late) peak_late = lateness;
        total_late += lateness;
        if (captured && memcmp(frame, previous_frame, frame_size) == 0) repeated++;
        uint8_t *swap = previous_frame;
        previous_frame = frame;
        frame = swap;
    }
    free(frame);
    free(previous_frame);
    CFRelease(surface);
    if (captured != frame_count || fflush(stdout) != 0) return 1;

    FILE *timing = fopen(argv[4], "w");
    if (!timing) {
        perror("timing JSON");
        return 1;
    }
    fprintf(timing,
            "{\"sampledFrames\":%lu,\"adjacentRepeatedFrames\":%lu,"
            "\"firstSampleOffsetSeconds\":%.9f,\"sampleSpanSeconds\":%.9f,"
            "\"meanLatenessSeconds\":%.9f,\"maxLatenessSeconds\":%.9f}\n",
            captured, repeated, first - start, last - first, total_late / captured, peak_late);
    return fclose(timing) == 0 ? 0 : 1;
}
