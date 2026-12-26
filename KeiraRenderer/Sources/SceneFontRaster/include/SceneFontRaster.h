// SPDX-License-Identifier: MIT
#pragma once

#include <CoreText/CoreText.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Only simple left-to-right labels with one glyph per character are eligible.
// A zero glyph marks a character drawn by the system fallback face.
bool KeiraLabelMetrics(CTFontRef font, CTLineRef line, const UniChar *text, size_t count,
                       CGGlyph *glyphs, CGSize *advances, CGRect *bounds);

// Draw a single shaped run into a transparent, premultiplied 32-bit bitmap.
// Alignment is -1 for left, 0 for centered, 1 for right. The anchor is
// measured from the upper left. On failure the caller can draw with Core Text.
bool KeiraDrawGlyphRun(CGContextRef context, CFDataRef bytes, double em,
                       const CGGlyph *glyphs, const CGPoint *positions, const UniChar *text, size_t count,
                       int alignment, double anchorX, double anchorY, bool trailingSpace);

#ifdef __cplusplus
}
#endif
