// SPDX-License-Identifier: MIT
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    const char *name;
    int width, height, channels, columns, rows, wrap;
} ScenePattern;

const ScenePattern *scenePatternLookup(const char *name);
bool scenePatternDraw(const ScenePattern *pattern, uint8_t *pixels, size_t length);
