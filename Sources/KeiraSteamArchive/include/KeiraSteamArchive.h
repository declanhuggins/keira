#include <stddef.h>
#include <sys/types.h>

typedef enum { SteamZIP, SteamGZip, SteamLZMA } SteamArchiveFormat;

// Expand exactly one entry into caller-bounded memory. Never extract a path.
ssize_t KeiraSteamExpand(SteamArchiveFormat format, const void *input, size_t length,
                         void *output, size_t capacity);
