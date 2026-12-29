#ifndef RAAVU_ZLIB_H
#define RAAVU_ZLIB_H

#include <stdint.h>

/// Streams an RFC 1952 gzip file at `src_path` to `dst_path`, failing if the decompressed size
/// exceeds `max_bytes` or the gzip stream is corrupt or has trailing garbage.
/// Returns 0 on success, negative error code on failure.
int raavu_gunzip_file(const char *src_path, const char *dst_path, int64_t max_bytes);

#endif
