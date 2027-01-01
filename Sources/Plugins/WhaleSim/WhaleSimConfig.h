// Pure-C parser for WhaleSimConfig.plist.  It intentionally has no
// Foundation dependency so the same configuration logic can be unit-tested
// on Linux and reused by WhaleSim.m.
#ifndef WHALE_SIM_CONFIG_H
#define WHALE_SIM_CONFIG_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int enabled;
    char version[64];
    char build[64];
    char model[64];
    char device_name[128];
    int idiom;
    int has_idiom;
} WhaleSimConfig;

// Returns 0 on success.  Unknown/missing keys keep zero/default values.
int WhaleSimConfigParseXML(const char* xml, WhaleSimConfig* out);
int WhaleSimConfigParseFile(const char* path, WhaleSimConfig* out);

#ifdef __cplusplus
}
#endif

#endif
