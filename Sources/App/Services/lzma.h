/*
 * Minimal public-domain liblzma decoding interface for iOS builds.
 * Declarations and ABI layout match XZ Utils liblzma (public domain).
 */
#ifndef WC_MINIMAL_LZMA_H
#define WC_MINIMAL_LZMA_H

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    LZMA_OK = 0,
    LZMA_STREAM_END = 1,
    LZMA_NO_CHECK = 2,
    LZMA_UNSUPPORTED_CHECK = 3,
    LZMA_GET_CHECK = 4,
    LZMA_MEM_ERROR = 5,
    LZMA_MEMLIMIT_ERROR = 6,
    LZMA_FORMAT_ERROR = 7,
    LZMA_OPTIONS_ERROR = 8,
    LZMA_DATA_ERROR = 9,
    LZMA_BUF_ERROR = 10,
    LZMA_PROG_ERROR = 11,
    LZMA_RET_ENUM_GUARD = (1 << 30)
} lzma_ret;

typedef enum {
    LZMA_RUN = 0,
    LZMA_SYNC_FLUSH = 1,
    LZMA_FULL_FLUSH = 2,
    LZMA_FINISH = 3,
    LZMA_ACTION_ENUM_GUARD = (1 << 30)
} lzma_action;

typedef enum {
    LZMA_RESERVED_ENUM = 0,
    LZMA_RESERVED_ENUM_GUARD = (1 << 30)
} lzma_reserved_enum;

typedef struct {
    void *(*alloc)(void *opaque, __SIZE_TYPE__ nmemb, __SIZE_TYPE__ size);
    void (*free)(void *opaque, void *ptr);
    void *opaque;
} lzma_allocator;

typedef struct lzma_internal_s lzma_internal;

typedef struct {
    const unsigned char *next_in;
    __SIZE_TYPE__ avail_in;
    __UINT64_TYPE__ total_in;
    unsigned char *next_out;
    __SIZE_TYPE__ avail_out;
    __UINT64_TYPE__ total_out;
    const lzma_allocator *allocator;
    lzma_internal *internal;
    void *reserved_ptr1;
    void *reserved_ptr2;
    void *reserved_ptr3;
    void *reserved_ptr4;
    __UINT64_TYPE__ reserved_int1;
    __UINT64_TYPE__ reserved_int2;
    __SIZE_TYPE__ reserved_int3;
    __SIZE_TYPE__ reserved_int4;
    lzma_reserved_enum reserved_enum1;
    lzma_reserved_enum reserved_enum2;
} lzma_stream;

#define LZMA_STREAM_INIT { NULL, 0, 0, NULL, 0, 0, NULL, NULL, NULL, NULL, NULL, NULL, 0, 0, 0, 0, LZMA_RESERVED_ENUM, LZMA_RESERVED_ENUM }
#define LZMA_CONCATENATED 0x08

lzma_ret lzma_stream_decoder(lzma_stream *strm, __UINT64_TYPE__ memlimit, __UINT32_TYPE__ flags);
lzma_ret lzma_code(lzma_stream *strm, lzma_action action);
void lzma_end(lzma_stream *strm);

#ifdef __cplusplus
}
#endif
#endif
