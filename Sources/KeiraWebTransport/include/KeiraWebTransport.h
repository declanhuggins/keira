#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

bool KeiraIsPublicAddress(const char *address);
typedef struct {
    size_t length;
    long status;
    int64_t retryAfter;
    char mimeType[96];
} KeiraWebResponse;

// One fresh HTTPS connection. No redirects, proxy, credentials, cookies or persistent state.
KeiraWebResponse KeiraWebGet(const char *url, const char *agent, uint8_t *buffer,
                             size_t capacity, void *token, bool (*cancelled)(void *));
