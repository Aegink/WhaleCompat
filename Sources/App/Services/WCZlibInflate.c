//
//  WCZlibInflate.c
//  gzip 内存解压（带输出字节硬上限、分块输入与无进展保护，防压缩炸弹与死循环）。
//

#include "WCZlibInflate.h"
#include <limits.h>
#include <stdint.h>
#include <zlib.h>
#include <stdlib.h>
#include <string.h>

#ifndef WC_GZIP_MAX_OUTPUT_BYTES
#define WC_GZIP_MAX_OUTPUT_BYTES (512ULL * 1024ULL * 1024ULL)
#endif

void *WCZlibInflate(const void *src, size_t srcLen, size_t *outLen) {
    if (outLen) *outLen = 0;
    if (!src || srcLen == 0) return NULL;

    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (inflateInit2(&stream, 15 + 32) != Z_OK) return NULL;

    size_t maxCap = (size_t)WC_GZIP_MAX_OUTPUT_BYTES;
    size_t capacity = 1 << 20;
    if (capacity > maxCap) capacity = maxCap;
    size_t length = 0;
    unsigned char *buffer = (unsigned char *)malloc(capacity);
    if (!buffer) {
        inflateEnd(&stream);
        return NULL;
    }

    size_t inputOffset = 0;
    int result = Z_OK;
    while (1) {
        if (stream.avail_in == 0 && inputOffset < srcLen) {
            size_t remaining = srcLen - inputOffset;
            size_t chunk = remaining > (64ULL * 1024ULL * 1024ULL) ? (64ULL * 1024ULL * 1024ULL) : remaining;
            stream.next_in = (Bytef *)((const unsigned char *)src + inputOffset);
            stream.avail_in = (uInt)chunk;
            inputOffset += chunk;
        }
        if (length == capacity) {
            if ((uint64_t)capacity >= (uint64_t)maxCap) {
                free(buffer);
                inflateEnd(&stream);
                return NULL;
            }
            size_t nextCapacity = (capacity > maxCap / 2) ? maxCap : (capacity * 2);
            unsigned char *grown = (unsigned char *)realloc(buffer, nextCapacity);
            if (!grown) {
                free(buffer);
                inflateEnd(&stream);
                return NULL;
            }
            buffer = grown;
            capacity = nextCapacity;
        }

        stream.next_out = buffer + length;
        stream.avail_out = (uInt)(capacity - length);
        uInt prevIn = stream.avail_in;
        uInt prevOut = stream.avail_out;

        result = inflate(&stream, Z_NO_FLUSH);
        length = capacity - stream.avail_out;

        if (result == Z_STREAM_END) break;
        if (result == Z_OK) continue;
        if (result == Z_BUF_ERROR && stream.avail_in > 0 && stream.avail_in == prevIn && stream.avail_out == prevOut) {
            free(buffer);
            inflateEnd(&stream);
            return NULL;
        }
        if (result == Z_BUF_ERROR && inputOffset >= srcLen && stream.avail_in == 0) {
            free(buffer);
            inflateEnd(&stream);
            return NULL;
        }
        if (result != Z_BUF_ERROR) {
            free(buffer);
            inflateEnd(&stream);
            return NULL;
        }
    }

    inflateEnd(&stream);
    if (outLen) *outLen = length;
    return buffer;
}
