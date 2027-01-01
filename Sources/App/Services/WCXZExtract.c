//
//  WCXZExtract.c
//  使用 iOS SDK 自带 liblzma 解压 .deb 内的 data.tar.xz / control.tar.xz。
//  安全加固：
//  1) 限制 xz 字典内存上限与总解压输出字节，防压缩炸弹导致 OOM（被系统杀死中断）；
//  2) 使用 LZMA_FINISH 配合完整内存输入，确保单个 .xz 流结束时返回 LZMA_STREAM_END
//     （原实现 LZMA_CONCATENATED + LZMA_RUN 永不返回 STREAM_END，会死循环空转）；
//  3) 检测无进展循环，避免异常流死循环。
//

#include "WCXZExtract.h"

#include <lzma.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef WC_XZ_MAX_OUTPUT_BYTES
#define WC_XZ_MAX_OUTPUT_BYTES (512ULL * 1024ULL * 1024ULL)
#endif

#ifndef WC_XZ_MAX_DICT_MEMORY_BYTES
#define WC_XZ_MAX_DICT_MEMORY_BYTES (256ULL * 1024ULL * 1024ULL)
#endif

static char *wc_strdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

static int wc_fail(char **err, uint8_t *buffer, lzma_stream *strm, int code, const char *msg) {
    if (buffer) free(buffer);
    if (strm) lzma_end(strm);
    if (err) *err = wc_strdup(msg);
    return code;
}

int WCXZExtractMemory(const void *src, size_t srcLen,
                      void **out, size_t *outLen, char **err) {
    if (out) *out = NULL;
    if (outLen) *outLen = 0;
    if (err) *err = NULL;
    if (!src || srcLen == 0 || !out || !outLen) {
        if (err) *err = wc_strdup("xz 输入为空或输出参数无效。");
        return 1;
    }

    lzma_stream strm = LZMA_STREAM_INIT;
    lzma_ret ret = lzma_stream_decoder(&strm, (uint64_t)WC_XZ_MAX_DICT_MEMORY_BYTES, LZMA_CONCATENATED);
    if (ret != LZMA_OK) {
        if (err) *err = wc_strdup("当前系统无法初始化 xz 解码器。");
        return 2;
    }

    const size_t maxCap = (size_t)WC_XZ_MAX_OUTPUT_BYTES;
    size_t capacity = 1 << 20;
    if (capacity > maxCap) capacity = maxCap;
    size_t totalWritten = 0;
    uint8_t *buffer = (uint8_t *)malloc(capacity);
    if (!buffer) {
        lzma_end(&strm);
        if (err) *err = wc_strdup("内存不足，无法解压 xz 数据。");
        return 3;
    }

    strm.next_in = (const uint8_t *)src;
    strm.avail_in = srcLen;

    while (1) {
        if (totalWritten == capacity) {
            if (capacity >= maxCap) {
                return wc_fail(err, buffer, &strm, 5, "xz 解压超出 512MB 大小安全上限，已中止以防内存耗尽。");
            }
            size_t nextCapacity = (capacity > maxCap / 2) ? maxCap : (capacity * 2);
            uint8_t *grown = (uint8_t *)realloc(buffer, nextCapacity);
            if (!grown) {
                return wc_fail(err, buffer, &strm, 4, "解压输出内存分配失败，已中止。");
            }
            buffer = grown;
            capacity = nextCapacity;
        }

        strm.next_out = buffer + totalWritten;
        strm.avail_out = capacity - totalWritten;
        size_t prevIn = strm.avail_in;
        size_t prevOut = strm.avail_out;

        ret = lzma_code(&strm, LZMA_FINISH);
        totalWritten = capacity - strm.avail_out;

        if (ret == LZMA_STREAM_END) {
            break;
        }
        if (ret == LZMA_MEMLIMIT_ERROR) {
            return wc_fail(err, buffer, &strm, 5, "xz 字典内存需求超出安全上限，已中止。");
        }
        if (ret == LZMA_BUF_ERROR) {
            return wc_fail(err, buffer, &strm, 5, "xz 数据不完整或格式损坏，解压中止。");
        }
        if (ret != LZMA_OK) {
            char message[256];
            snprintf(message, sizeof(message), "xz 解压失败（错误码 %d）。", (int)ret);
            return wc_fail(err, buffer, &strm, 5, message);
        }
        if (strm.avail_in == prevIn && strm.avail_out == prevOut) {
            return wc_fail(err, buffer, &strm, 5, "xz 解压无进展（异常压缩流），已中止。");
        }
    }

    lzma_end(&strm);
    *out = buffer;
    *outLen = totalWritten;
    return 0;
}
