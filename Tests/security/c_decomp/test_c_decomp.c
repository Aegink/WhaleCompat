// 小鲸兼容安全回归测试：WCZlibInflate 与 WCXZExtractMemory 的往返解压与压缩炸弹上限测试。
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#include <lzma.h>
#include "WCZlibInflate.h"
#include "WCXZExtract.h"

int main(void) {
    // 1. gzip 正常往返
    const char *msg = "hello whalecompat safe decompress roundtrip";
    uLong clen = compressBound(strlen(msg));
    unsigned char *cbuf = (unsigned char *)malloc(clen);
    assert(compress2(cbuf, &clen, (const Bytef *)msg, strlen(msg), 6) == Z_OK);
    size_t outLen = 0;
    unsigned char *dec = (unsigned char *)WCZlibInflate(cbuf, clen, &outLen);
    assert(dec != NULL && outLen == strlen(msg) && memcmp(dec, msg, outLen) == 0);
    free(dec);
    free(cbuf);

    // 2. gzip 压缩炸弹：32MB 全零数据超过 8MB 测试阈值，必须干净拒绝且不返回大缓冲
    size_t rawLen = 32 * 1024 * 1024;
    unsigned char *raw = (unsigned char *)calloc(1, rawLen);
    uLong gzLen = compressBound(rawLen);
    unsigned char *gz = (unsigned char *)malloc(gzLen);
    assert(compress2(gz, &gzLen, raw, rawLen, 9) == Z_OK);
    size_t bombOut = 123;
    unsigned char *bombDec = (unsigned char *)WCZlibInflate(gz, gzLen, &bombOut);
    assert(bombDec == NULL && bombOut == 0);
    free(gz);
    free(raw);

    // 3. xz 正常往返（同时验证 LZMA_FINISH 修复后正常返回 LZMA_STREAM_END 不死循环）
    const char *m2 = "engine pack xz payload sample content";
    size_t cap = lzma_stream_buffer_bound(strlen(m2));
    uint8_t *xz = (uint8_t *)malloc(cap);
    size_t pos = 0;
    assert(lzma_easy_buffer_encode(6, LZMA_CHECK_CRC64, NULL, (const uint8_t *)m2, strlen(m2), xz, &pos, cap) == LZMA_OK);
    void *xout = NULL;
    size_t xoutLen = 0;
    char *err = NULL;
    int rc = WCXZExtractMemory(xz, pos, &xout, &xoutLen, &err);
    assert(rc == 0 && xoutLen == strlen(m2) && memcmp(xout, m2, xoutLen) == 0);
    free(xout);
    free(xz);
    free(err);

    // 4. xz 拼接流（多流串联）往返
    size_t partLen = strlen(m2);
    size_t partCap = lzma_stream_buffer_bound(partLen);
    uint8_t *xz1 = (uint8_t *)malloc(partCap);
    uint8_t *xz2 = (uint8_t *)malloc(partCap);
    size_t p1 = 0, p2 = 0;
    assert(lzma_easy_buffer_encode(6, LZMA_CHECK_CRC64, NULL, (const uint8_t *)m2, partLen, xz1, &p1, partCap) == LZMA_OK);
    assert(lzma_easy_buffer_encode(6, LZMA_CHECK_CRC64, NULL, (const uint8_t *)m2, partLen, xz2, &p2, partCap) == LZMA_OK);
    uint8_t *concat = (uint8_t *)malloc(p1 + p2);
    memcpy(concat, xz1, p1);
    memcpy(concat + p1, xz2, p2);
    void *cOut = NULL; size_t cLen = 0; char *cErr = NULL;
    int crc = WCXZExtractMemory(concat, p1 + p2, &cOut, &cLen, &cErr);
    assert(crc == 0 && cLen == partLen * 2 && memcmp(cOut, m2, partLen) == 0 && memcmp((char *)cOut + partLen, m2, partLen) == 0);
    free(cOut); free(cErr); free(concat); free(xz1); free(xz2);

    // 5. xz 压缩炸弹：16MB 全零数据超过 8MB 测试阈值，拒绝返回非 0 与清晰中文错误
    size_t xrawLen = 16 * 1024 * 1024;
    uint8_t *xraw = (uint8_t *)calloc(1, xrawLen);
    size_t xcap = lzma_stream_buffer_bound(xrawLen);
    uint8_t *xxz = (uint8_t *)malloc(xcap);
    size_t xpos = 0;
    assert(lzma_easy_buffer_encode(6, LZMA_CHECK_CRC64, NULL, xraw, xrawLen, xxz, &xpos, xcap) == LZMA_OK);
    void *xb = NULL;
    size_t xbLen = 0;
    char *xerr = NULL;
    int brc = WCXZExtractMemory(xxz, xpos, &xb, &xbLen, &xerr);
    assert(brc != 0 && xb == NULL && xerr != NULL);
    fprintf(stderr, "xz bomb rejected rc=%d err=%s\n", brc, xerr);
    free(xb);
    free(xerr);
    free(xxz);
    free(xraw);

    // 6. 截断/损坏 xz 必须返回非 0 且不崩溃
    const char *bad = "not an xz stream at all";
    void *bo = NULL; size_t bl = 0; char *be = NULL;
    assert(WCXZExtractMemory(bad, strlen(bad), &bo, &bl, &be) != 0 && bo == NULL);
    free(be);

    printf("C decompressor security tests PASSED\n");
    return 0;
}
