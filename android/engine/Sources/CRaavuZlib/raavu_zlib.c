#include "raavu_zlib.h"

#include <stdio.h>
#include <stdlib.h>
#include <zlib.h>

#define RAAVU_ZLIB_CHUNK 65536

int raavu_gunzip_file(const char *src_path, const char *dst_path, int64_t max_bytes) {
    if (!src_path || !dst_path || max_bytes <= 0) return -1;

    FILE *in = fopen(src_path, "rb");
    if (!in) return -2;

    FILE *out = fopen(dst_path, "wb");
    if (!out) {
        fclose(in);
        return -3;
    }

    unsigned char *in_buf = (unsigned char *)malloc(RAAVU_ZLIB_CHUNK);
    unsigned char *out_buf = (unsigned char *)malloc(RAAVU_ZLIB_CHUNK);
    if (!in_buf || !out_buf) {
        free(in_buf);
        free(out_buf);
        fclose(in);
        fclose(out);
        return -4;
    }

    z_stream strm;
    strm.zalloc = Z_NULL;
    strm.zfree = Z_NULL;
    strm.opaque = Z_NULL;
    strm.avail_in = 0;
    strm.next_in = Z_NULL;

    int rc = inflateInit2(&strm, MAX_WBITS + 16);
    if (rc != Z_OK) {
        free(in_buf);
        free(out_buf);
        fclose(in);
        fclose(out);
        return -5;
    }

    int result = 0;
    int saw_member = 0;
    int member_ended = 0;
    int64_t total_out = 0;

    for (;;) {
        size_t n = fread(in_buf, 1, RAAVU_ZLIB_CHUNK, in);
        if (ferror(in)) {
            result = -6;
            break;
        }
        if (n == 0) break;

        strm.avail_in = (uInt)n;
        strm.next_in = in_buf;

        while (strm.avail_in > 0) {
            if (member_ended) {
                if (inflateReset(&strm) != Z_OK) {
                    result = -7;
                    break;
                }
                member_ended = 0;
            }
            saw_member = 1;
            do {
                strm.avail_out = RAAVU_ZLIB_CHUNK;
                strm.next_out = out_buf;
                rc = inflate(&strm, Z_NO_FLUSH);
                if (rc != Z_OK && rc != Z_STREAM_END) {
                    result = -8;
                    break;
                }
                size_t produced = RAAVU_ZLIB_CHUNK - strm.avail_out;
                if (produced > 0) {
                    total_out += (int64_t)produced;
                    if (total_out > max_bytes) {
                        result = -9;
                        break;
                    }
                    if (fwrite(out_buf, 1, produced, out) != produced) {
                        result = -10;
                        break;
                    }
                }
                if (rc == Z_STREAM_END) {
                    member_ended = 1;
                    break;
                }
            } while (strm.avail_out == 0);
            if (result != 0) break;
        }
        if (result != 0) break;
    }

    inflateEnd(&strm);
    free(in_buf);
    free(out_buf);
    fclose(in);
    if (fclose(out) != 0 && result == 0) {
        result = -11;
    }
    if (result == 0 && (!saw_member || !member_ended)) {
        result = -12;
    }
    return result;
}
