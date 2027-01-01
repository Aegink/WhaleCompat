// whale_patch_bridge.h - WhaleCompat (小鲸兼容) additions for the upstream
// Encore-Lite 0.6.10 `encore-patch` source.
//
// This header is included by the transformed `tweak/patcher/main.mm` only when
// the `-DWHALE_TROLLSTORE=1` build is used.  It is intentionally header-only:
// the conversion orchestration itself is inserted into main.mm so it can
// reach the file-static upstream functions (makeStandalone, settingsFrom,
// probe, ...).  Everything here is generic Foundation/C++ glue.
//
// The upstream commit is pinned:
//   21b9b75374254f456eb44e32f0ff9b6282a5fef8 (0.6.10)
#pragma once

#import <Foundation/Foundation.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#include "whale_zip.h"

// ---------------------------------------------------------------------------
// Constants shared with the Swift/Engine layer and the packaging scripts.
// ---------------------------------------------------------------------------

#define WHALE_HELPER_API 1
#define WHALE_UPSTREAM_COMMIT "21b9b75374254f456eb44e32f0ff9b6282a5fef8"
#define WHALE_DEB_VERSION "0.6.10"
#define WHALE_SUPPORTED_HOSTS "16.x,17.0-17.3"

// Exact single-line `version` output.  Kept on one physical line so the Swift
// side and the test suite can compare byte-for-byte.
#define WHALE_VERSION_JSON "{\"helperApi\":1,\"upstreamCommit\":\"21b9b75374254f456eb44e32f0ff9b6282a5fef8\",\"debResourceVersion\":\"0.6.10\",\"supportedHosts\":\"16.x,17.0-17.3\",\"modes\":[\"convert\"]}"

// Exit codes reserved by the WhaleCompat convert path (see README).
enum {
    WHALE_EXIT_OK = 0,
    WHALE_EXIT_GENERAL = 1,
    WHALE_EXIT_BAD_INPUT = 2,          // input missing/unreadable or bad usage
    WHALE_EXIT_UNSUPPORTED_HOST = 21,  // not iOS 16.x or 17.0-17.3
    WHALE_EXIT_ENCRYPTED = 22,         // FairPlay cryptid present; never decrypted
    WHALE_EXIT_HIGH_MINOS = 23,        // MinimumOSVersion >= 26 without --allow-high-minos
    WHALE_EXIT_MISSING_RESOURCE = 24,  // host-specific data/libraries dir incomplete
    WHALE_EXIT_APPLE_APP = 25,         // Apple's own app rejected
    WHALE_EXIT_BAD_ENGINE = 26,        // --engine-dir missing/invalid
};

// ---------------------------------------------------------------------------
// JSON event stream.  Every line is serialized with NSJSONSerialization so
// quotes/newlines inside messages are escaped correctly.
// ---------------------------------------------------------------------------

// C++17 inline variable: one definition even if the header is included by
// several translation units.  The patcher is a single TU, but keep it robust.
inline bool gWhaleJsonMode = false;
static inline bool whaleJsonMode(void) { return gWhaleJsonMode; }
static inline void whaleSetJsonMode(bool on) { gWhaleJsonMode = on; }

static inline NSString *whaleJSONLine(NSDictionary *object) {
    if (![NSJSONSerialization isValidJSONObject:object]) return nil;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:0
                                                     error:&error];
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static inline void whaleEmit(NSString *event, NSDictionary *extra) {
    NSMutableDictionary *o = [NSMutableDictionary dictionary];
    o[@"event"] = event ?: @"";
    if (extra) [o addEntriesFromDictionary:extra];
    NSString *line = whaleJSONLine(o);
    if (line) {
        fputs(line.UTF8String, stdout);
        fputc('\n', stdout);
        fflush(stdout);
    }
}

static inline void whaleEmitStage(NSString *stage, NSString *message) {
    whaleEmit(@"stage", @{@"stage": stage ?: @"", @"message": message ?: @""});
}
static inline void whaleEmitLog(NSString *message) {
    whaleEmit(@"log", @{@"message": message ?: @""});
}
static inline void whaleEmitDone(NSString *output) {
    whaleEmit(@"done", @{@"success": @YES, @"output": output ?: @""});
}
static inline void whaleEmitError(int code, NSString *message) {
    whaleEmit(@"error", @{@"code": @(code), @"message": message ?: @""});
}

// Forward declaration of the signing hook.  It is defined in the WhaleCompat
// convert block of main.mm, but writeSigned() (earlier in the same TU) calls
// it, so it must be visible here.  Only compiled for the TrollStore helper.
#if defined(WHALE_TROLLSTORE) && WHALE_TROLLSTORE
static int whaleSignChange(NSString *name, NSString *identifier,
                           NSString *entitlementsName);
#endif

// ---------------------------------------------------------------------------
// Filesystem helpers (self-contained; the upstream `remove`/`makeFolder`
// statics are defined later in main.mm and are not visible at this point).
// ---------------------------------------------------------------------------

static inline BOOL whalePathExists(NSString *path, BOOL *isDir) {
    return [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:isDir];
}

static inline BOOL whaleMakeDirs(NSString *path) {
    NSError *error = nil;
    return [[NSFileManager defaultManager] createDirectoryAtPath:path
                                     withIntermediateDirectories:YES
                                                      attributes:nil
                                                           error:&error];
}

// Recursively remove a path.  Never follows the final symlink's target for
// deletion (NSFileManager removeItemAtPath does not).
static inline BOOL whaleRemoveTree(NSString *path) {
    if (!path.length) return YES;
    NSError *error = nil;
    BOOL ok = [[NSFileManager defaultManager] removeItemAtPath:path error:&error];
    if (!ok && error.code != NSFileNoSuchFileError) return NO;
    return YES;
}

// Copy a directory tree (used when the input is an already-unpacked .app).
static inline BOOL whaleCopyTree(NSString *from, NSString *to, NSError **error) {
    return [[NSFileManager defaultManager] copyItemAtPath:from toPath:to error:error];
}

// ---------------------------------------------------------------------------
// Engine directory / work directory resolution.
// ---------------------------------------------------------------------------

static inline NSString *whaleEngineDirFromEnv(void) {
    const char *env = getenv("WHALE_ENGINE_DIR");
    if (env && *env) return [NSString stringWithUTF8String:env];
    return nil;
}

static inline NSString *whaleWorkBase(void) {
    const char *asked = getenv("ENCORE_TROLL_WORK");
    if (asked && *asked) return [NSString stringWithUTF8String:asked];
    NSString *tmp = NSTemporaryDirectory();
    if (tmp.length) return [tmp stringByAppendingPathComponent:@"whale-convert"];
    return @"/private/var/tmp/whale-convert";
}

// Resolve the ldid binary used for the optional in-process ad-hoc signing
// step.  The outer WhaleCompat pipeline re-signs everything anyway, so a
// missing ldid is a non-fatal warning (see whaleSignChange in main.mm).
static inline NSString *whaleLdidPath(void) {
    const char *env = getenv("WHALE_LDID");
    if (env && *env) {
        NSString *p = [NSString stringWithUTF8String:env];
        if (whalePathExists(p, NULL)) return p;
    }
    NSString *bundle = [[NSBundle mainBundle] executablePath];
    if (bundle.length) {
        NSString *beside = [bundle.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"ldid"];
        if (whalePathExists(beside, NULL)) return beside;
    }
    NSString *usrBin = @"/usr/bin/ldid";
    if (whalePathExists(usrBin, NULL)) return usrBin;
    return nil;
}

// Minimal ZIP extraction wrapper used by the convert command.  Returns YES
// on success; on failure `error` is a Chinese, user-facing message.
static inline BOOL whaleExtractIPA(NSString *ipaPath, NSString *destDir, NSString **error) {
    std::string err;
    if (!whalezip::extract(ipaPath.fileSystemRepresentation,
                           destDir.fileSystemRepresentation, err)) {
        if (error) *error = [NSString stringWithFormat:@"解包 IPA 失败：%s", err.c_str()];
        return NO;
    }
    return YES;
}
