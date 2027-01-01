//
//  WCXZExtract.h
//  小鲸兼容：从 iOS 原生 liblzma 解压 .deb 内的 data.tar.xz / control.tar.xz。
//

#ifndef WCXZExtract_h
#define WCXZExtract_h

#include <stddef.h>

/// 解压 xz 内存数据。成功返回 0，*out 由调用方 free，*outLen 为解压长度。
/// 失败返回非 0；若 err 非 NULL，会写入可释放的中文错误字符串（调用方 free）。
int WCXZExtractMemory(const void *src, size_t srcLen,
                      void **out, size_t *outLen, char **err);

#endif
