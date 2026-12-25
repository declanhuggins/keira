#include "KeiraSteamArchive.h"

// macOS ships libarchive but omits archive.h from the SDK.
struct archive;
struct archive_entry;
extern struct archive *archive_read_new(void);
extern int archive_read_support_format_zip(struct archive *);
extern int archive_read_support_format_raw(struct archive *);
extern int archive_read_support_filter_gzip(struct archive *);
extern int archive_read_support_filter_lzma(struct archive *);
extern int archive_read_open_memory(struct archive *, const void *, size_t);
extern int archive_read_next_header(struct archive *, struct archive_entry **);
extern ssize_t archive_read_data(struct archive *, void *, size_t);
extern int archive_read_free(struct archive *);

ssize_t KeiraSteamExpand(SteamArchiveFormat format, const void *input, size_t length,
                         void *output, size_t capacity) {
    struct archive *reader = archive_read_new();
    if (!reader) return -1;
    struct archive_entry *entry;
    ssize_t result = -1;
    // Require in-process decoders (ARCHIVE_OK). Never use a program filter.
    if (format == SteamZIP) {
        if (archive_read_support_format_zip(reader)) goto done;
    } else {
        if (archive_read_support_format_raw(reader)) goto done;
        if (format == SteamLZMA ? archive_read_support_filter_lzma(reader)
                                 : archive_read_support_filter_gzip(reader)) goto done;
    }
    if (archive_read_open_memory(reader, input, length) ||
        archive_read_next_header(reader, &entry)) goto done;
    ssize_t count = archive_read_data(reader, output, capacity);
    unsigned char extra;
    if (count > 0 && archive_read_data(reader, &extra, 1) == 0 &&
        archive_read_next_header(reader, &entry) == 1 /* ARCHIVE_EOF */) result = count;
done:
    archive_read_free(reader);
    return result;
}
