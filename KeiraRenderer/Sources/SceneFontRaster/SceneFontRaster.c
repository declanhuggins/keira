// SPDX-License-Identifier: MIT
#include "SceneFontRaster.h"

#include <math.h>

#ifdef KEIRA_FREETYPE
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_GLYPH_H
#include FT_MODULE_H
#include <stdlib.h>
#include <stddef.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <string.h>

// All allocations for a face, hinting and glyph masks share one budget.
// The library only sees the already validated, in-memory font bytes.
enum { memoryLimit = 32 * 1024 * 1024 };
typedef union { size_t size; max_align_t alignment; } Block;

static void *allocate(FT_Memory memory, long size) {
    size_t *used = memory->user;
    if (size <= 0 || (size_t)size > memoryLimit - *used) return NULL;
    Block *block = malloc(sizeof(Block) + size);
    if (!block) return NULL;
    *used += size;
    block->size = size;
    return block + 1;
}

static void release(FT_Memory memory, void *pointer) {
    if (pointer) {
        Block *block = (Block *)pointer - 1;
        *(size_t *)memory->user -= block->size;
        free(block);
    }
}

static void *resize(FT_Memory memory, long oldSize, long newSize, void *pointer) {
    if (!pointer) return allocate(memory, newSize);
    Block *old = (Block *)pointer - 1;
    size_t *used = memory->user;
    if (newSize <= 0 || (size_t)newSize > memoryLimit - *used + old->size) return NULL;
    const size_t previous = old->size;
    Block *block = realloc(old, sizeof(Block) + newSize);
    if (!block) return NULL;
    *used = *used - previous + newSize;
    block->size = newSize;
    return block + 1;
}

// Only a system-installed face selected by Core Text is eligible. No URL
// from the scene reaches this code. Keep the original Core Text drawing
// path for collections, unavailable fonts and restricted processes.
typedef struct {
    FT_Face face;
    void *bytes;
    size_t length;
} SystemFace;

static void loadSystemFace(FT_Library library, CTFontRef font, double em, SystemFace *out) {
    const char root[] = "/System/Library/Fonts/";
    UInt8 path[PATH_MAX];
    CFTypeRef url = CTFontCopyAttribute(font, kCTFontURLAttribute);
    if (!url) return;
    bool allowed = CFGetTypeID(url) == CFURLGetTypeID() && CFURLIsFileReferenceURL(url) == false &&
                   CFURLGetFileSystemRepresentation(url, false, path, sizeof(path)) &&
                   strncmp((const char *)path, root, sizeof(root) - 1) == 0 &&
                   !strstr((const char *)path, "/../");
    CFRelease(url);
    if (!allowed) return;
    int fd = open((const char *)path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK);
    if (fd < 0) return;
    struct stat st;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= 8 * 1024 * 1024) {
        void *bytes = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (bytes != MAP_FAILED) {
            out->bytes = bytes;
            out->length = (size_t)st.st_size;
        }
    }
    close(fd);
    if (!out->bytes || FT_New_Memory_Face(library, out->bytes, out->length, 0, &out->face)) return;
    if (out->face->num_faces != 1 || !FT_IS_SCALABLE(out->face) || FT_HAS_COLOR(out->face) ||
        FT_HAS_MULTIPLE_MASTERS(out->face) ||
        FT_Set_Char_Size(out->face, 0, lround(em * (64.0 * 72 / 300)), 300, 300)) {
        FT_Done_Face(out->face);
        out->face = NULL;
    }
}

// Bilinear sampling at the center of an odd-sized line lies half a texel
// from a sample center. Outside a glyph's own rectangle the mask is clear.
static void composite(const FT_Bitmap *b, unsigned char *out, size_t stride, bool halfX, bool halfY) {
    for (unsigned y = 0; y < b->rows; y++, out += stride) {
        const unsigned char *row = b->buffer + (size_t)y * b->pitch;
        for (unsigned x = 0; x < b->width; ++x) {
            unsigned sum = row[x];
            if (halfX && x) sum += row[x - 1];
            if (halfY && y) {
                const unsigned char *above = row - b->pitch;
                sum += above[x];
                if (halfX && x) sum += above[x - 1];
            }
            const unsigned coverage = sum >> (halfX + halfY);
            unsigned char *pixel = out + x * 4;
            unsigned value = coverage + (pixel[0] * (255 - coverage) + 127) / 255;
            pixel[0] = pixel[1] = pixel[2] = pixel[3] = (unsigned char)value;
        }
    }
}
#endif

static CTFontRef fallbackFont(double em) {
    return CTFontCreateWithName(CFSTR("ArialMT"), em, NULL);
}

bool KeiraLabelMetrics(CTFontRef font, CTLineRef line, const UniChar *text, size_t count,
                       CGGlyph *glyphs, CGSize *advances, CGRect *bounds) {
    if (!count || count > 4096 || CTLineGetGlyphCount(line) != (CFIndex)count) return false;
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    const bool complete = CTFontGetGlyphsForCharacters(font, text, glyphs, count);
    if (complete && CFArrayGetCount(runs) != 1) return false;
#ifndef KEIRA_FREETYPE
    if (!complete) return false;
#endif
    CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, glyphs, bounds, count);
    CFIndex offset = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(runs); ++i) {
        CTRunRef run = CFArrayGetValueAtIndex(runs, i);
        CFRange range = CTRunGetStringRange(run);
        if (range.location != offset || range.length != CTRunGetGlyphCount(run) ||
            range.length > (CFIndex)count - offset || (CTRunGetStatus(run) & kCTRunStatusRightToLeft)) return false;
        CTRunGetAdvances(run, CFRangeMake(0, 0), advances + offset);
        offset += range.length;
    }
    if (offset != (CFIndex)count) return false;
    double em = CTFontGetSize(font);
    CTFontRef fallback = complete ? NULL : fallbackFont(em);
    if (!complete && !fallback) return false;
    bool fallbackRun = false;
    for (size_t i = 0; i < count; ++i) {
        // Spaces following a missing glyph retain the substitute face's
        // advance until the next non-space character.
        fallbackRun = !glyphs[i] || (fallbackRun && text[i] == ' ');
        if (fallbackRun) {
            CGGlyph substitute;
            if (!fallback || !CTFontGetGlyphsForCharacters(fallback, text+i, &substitute, 1)) {
                if (fallback) CFRelease(fallback);
                return false;
            }
            // A decorative face may paint a visible block for its space.
            // Carry the substitute through both measurement and drawing.
            glyphs[i] = 0;
            CTFontGetBoundingRectsForGlyphs(fallback, kCTFontOrientationHorizontal, &substitute, bounds+i, 1);
            CTFontGetAdvancesForGlyphs(fallback, kCTFontOrientationHorizontal, &substitute, advances+i, 1);
            advances[i].width = round(advances[i].width * 64) / 64;
        }
        // Preserve linear advances. Pair-adjusted steps use the rasterizer's
        // 26.6 pixel grid before the pen moves by a whole scene pixel.
        if (glyphs[i] && !fallbackRun) {
            CGSize nominal;
            CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, glyphs+i, &nominal, 1);
            if (fabs(advances[i].width - nominal.width) > 0.0001)
                advances[i].width = round(advances[i].width * 64) / 64;
        }
    }
    if (fallback) CFRelease(fallback);
    return true;
}

bool KeiraDrawGlyphRun(CGContextRef context, CFDataRef bytes, double em,
                       const CGGlyph *glyphs, const CGPoint *positions, const UniChar *text, size_t count,
                       int alignment, double anchorX, double anchorY, bool trailingSpace) {
#ifndef KEIRA_FREETYPE
    return false;
#else
    if (!bytes || CFDataGetLength(bytes) <= 0 || CFDataGetLength(bytes) > 8 * 1024 * 1024 ||
        !context || !count || count > 4096 || !glyphs || !positions ||
        !(em >= 1 && em <= 4096) || !(fabs(anchorX) <= 16384 && fabs(anchorY) <= 16384) ||
        CGBitmapContextGetBitsPerPixel(context) != 32) return false;
    const size_t width = CGBitmapContextGetWidth(context), height = CGBitmapContextGetHeight(context);
    const size_t stride = CGBitmapContextGetBytesPerRow(context);
    unsigned char *out = CGBitmapContextGetData(context);
    if (!out || !width || !height || width > 8192 || height > 8192 ||
        width * height > 4194304 || stride < 4 * width) return false;

    size_t used = 0;
    struct FT_MemoryRec_ memory = { &used, allocate, release, resize };
    FT_Library library = NULL;
    if (FT_New_Library(&memory, &library)) return false;
    FT_Add_Default_Modules(library);
    CTFontRef fallback = NULL;
    SystemFace system = {0};
    FT_Face face = NULL;
    FT_Glyph *masks = calloc(count, sizeof(*masks));
    bool ok = false;
    if (!masks || FT_New_Memory_Face(library, CFDataGetBytePtr(bytes), CFDataGetLength(bytes), 0, &face) ||
        !FT_IS_SCALABLE(face) || FT_HAS_COLOR(face) || FT_HAS_MULTIPLE_MASTERS(face) ||
        FT_Set_Char_Size(face, 0, lround(em * (64.0 * 72 / 300)), 300, 300)) goto done;

    int left = 0, right = 0, ascent = (int)(face->size->metrics.ascender / 64);
    size_t area = 0;
    for (size_t i = 0; i < count; i++) {
        const double offset = positions[i].x - positions[0].x;
        if (!(fabs(offset) <= 16384)) goto done;
        FT_Face source = face;
        FT_UInt glyph = glyphs[i];
        if (!glyph) {
            if (!fallback) {
                fallback = fallbackFont(em);
                if (fallback) loadSystemFace(library, fallback, em, &system);
            }
            CGGlyph substitute;
            if (!fallback || !text || !CTFontGetGlyphsForCharacters(fallback, text+i, &substitute, 1)) goto done;
            if (!system.face || FT_Get_Char_Index(system.face, text[i]) != substitute) {
                CGRect box = CTFontGetBoundingRectsForGlyphs(fallback, kCTFontOrientationHorizontal, &substitute, NULL, 1);
                int edge = (int)lround(offset) + (int)ceil(CGRectGetMaxX(box));
                if (edge > right) right = edge;
                continue;
            }
            source = system.face;
            glyph = substitute;
        }
        if (FT_Load_Glyph(source, glyph, FT_LOAD_RENDER | FT_LOAD_NO_BITMAP)) goto done;
        const FT_GlyphSlot slot = source->glyph;
        if (slot->bitmap.pixel_mode != FT_PIXEL_MODE_GRAY || slot->bitmap.width > 8192 ||
            slot->bitmap.rows > 8192 || slot->bitmap.pitch < (int)slot->bitmap.width ||
            slot->bitmap_left < -16384 || slot->bitmap_left > 16384 ||
            slot->bitmap_top < -16384 || slot->bitmap_top > 16384) goto done;
        area += (size_t)slot->bitmap.width * slot->bitmap.rows;
        if (area > 4194304 || FT_Get_Glyph(slot, &masks[i])) goto done;
        const int start = (int)lround(offset) + slot->bitmap_left;
        if (start < left) left = start;
        const int edge = start + (int)slot->bitmap.width;
        if (edge > right) right = edge;
    }
    if (trailingSpace && glyphs[count-1]) right = (int)lround(positions[count-1].x - positions[0].x) +
        (int)(face->glyph->linearHoriAdvance / 65536);
    // Include the part of a glyph that extends left of the pen. Positive
    // bearings are still part of the authored line width.
    const int extent = right - left;
    const int anchor = alignment < 0 ? left : alignment > 0 ? right : left + (extent + 1) / 2;
    const int origin = (int)lround(anchorX) - anchor;
    const int baseline = (int)lround(anchorY) + ascent / 2;
    // Validate the full run before changing the destination.
    for (size_t i = 0; i < count; i++) {
        if (!masks[i]) continue;
        FT_BitmapGlyph g = (FT_BitmapGlyph)masks[i];
        g->left += origin + (int)lround(positions[i].x - positions[0].x);
        g->top = baseline - g->top;
        if (!g->bitmap.width || !g->bitmap.rows) continue;
        if (g->left < 0 || g->top < 0 || (size_t)g->left + g->bitmap.width > width ||
            (size_t)g->top + g->bitmap.rows > height) goto done;
    }
    CGContextFlush(context);
    for (size_t i = 0; i < count; i++) {
        if (!masks[i]) continue;
        FT_BitmapGlyph g = (FT_BitmapGlyph)masks[i];
        if (g->bitmap.width && g->bitmap.rows)
            composite(&g->bitmap, out + stride * g->top + 4 * g->left, stride,
                      alignment == 0 && (extent & 1), ascent & 1);
    }
    if (fallback) {
        CGContextSetShouldSmoothFonts(context, false);
        CGContextSetRGBFillColor(context, 1, 1, 1, 1);
        for (size_t i = 0; i < count; ++i) {
            if (glyphs[i] || masks[i]) continue;
            CGGlyph substitute;
            CTFontGetGlyphsForCharacters(fallback, text+i, &substitute, 1);
            CGPoint point = CGPointMake(origin + positions[i].x - positions[0].x, (double)height - baseline);
            CTFontDrawGlyphs(fallback, &substitute, &point, 1, context);
        }
    }
    ok = true;
done:
    if (fallback) CFRelease(fallback);
    if (masks) for (size_t i = 0; i < count; ++i) if (masks[i]) FT_Done_Glyph(masks[i]);
    free(masks);
    if (system.face) FT_Done_Face(system.face);
    if (system.bytes) munmap(system.bytes, system.length);
    if (face) FT_Done_Face(face);
    FT_Done_Library(library);
    return ok;
#endif
}
