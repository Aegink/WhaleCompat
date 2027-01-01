#ifndef WCZlibInflate_h
#define WCZlibInflate_h

#include <stddef.h>

/// 解压 gzip 内存数据。成功返回新分配缓冲区，调用方负责 free，并写入 outLen；失败返回 NULL。
void *WCZlibInflate(const void *src, size_t srcLen, size_t *outLen);

#endif
