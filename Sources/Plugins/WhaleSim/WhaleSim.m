// WhaleSim: built-in, dependency-free runtime version/device simulator.
// Copyright (C) 2026 WhaleCompat contributors; GPL-3.0-or-later.
//
// It intentionally links neither CydiaSubstrate nor ElleKit.  When disabled
// the constructor only locates configuration and returns without touching
// method implementations.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import "WhaleSimConfig.h"

#include <string.h>

static WhaleSimConfig g_whaleSimConfig;
static IMP g_origOSVersion = NULL;
static IMP g_origOSVersionString = NULL;
static IMP g_origAtLeast = NULL;
static IMP g_origSystemVersion = NULL;
static IMP g_origModel = NULL;
static IMP g_origName = NULL;

static NSOperatingSystemVersion WhaleSimOSVersion(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    NSOperatingSystemVersion v = {0,0,0};
    const char* s = g_whaleSimConfig.version;
    if (s && *s) {
        v.majorVersion = (NSInteger)strtol(s, NULL, 10);
        const char* dot = strchr(s, '.');
        if (dot) {
            v.minorVersion = (NSInteger)strtol(dot + 1, NULL, 10);
            const char* dot2 = strchr(dot + 1, '.');
            if (dot2) v.patchVersion = (NSInteger)strtol(dot2 + 1, NULL, 10);
        }
    }
    return v;
}

static NSString* WhaleSimOSVersionString(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    if (g_whaleSimConfig.version[0]) {
        return [NSString stringWithFormat:@"Version %s (Build %s)",
            g_whaleSimConfig.version,
            g_whaleSimConfig.build[0] ? g_whaleSimConfig.build : "0"];
    }
    return @"Version 17.0";
}

static BOOL WhaleSimAtLeast(id self, SEL _cmd, NSOperatingSystemVersion version) {
    (void)self; (void)_cmd;
    NSOperatingSystemVersion current = WhaleSimOSVersion(nil, nil);
    if (current.majorVersion != version.majorVersion)
        return current.majorVersion > version.majorVersion;
    if (current.minorVersion != version.minorVersion)
        return current.minorVersion > version.minorVersion;
    return current.patchVersion >= version.patchVersion;
}

static NSString* WhaleSimSystemVersion(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return [NSString stringWithUTF8String:g_whaleSimConfig.version];
}

static NSString* WhaleSimModel(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_whaleSimConfig.model[0] ? [NSString stringWithUTF8String:g_whaleSimConfig.model] : nil;
}

static NSString* WhaleSimDeviceName(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_whaleSimConfig.device_name[0] ? [NSString stringWithUTF8String:g_whaleSimConfig.device_name] : nil;
}

static NSString* WhaleSimConfigPath(void) {
    NSString* candidates[4];
    Dl_info info;
    if (dladdr((void*)&WhaleSimConfigPath, &info) && info.dli_fname) {
        NSString* own = [NSString stringWithUTF8String:info.dli_fname];
        NSString* dir = [own stringByDeletingLastPathComponent];
        candidates[0] = [dir stringByAppendingPathComponent:@"WhaleSimConfig.plist"];
        candidates[1] = [[dir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"WhaleSimConfig.plist"];
    } else {
        candidates[0] = nil;
        candidates[1] = nil;
    }
    candidates[2] = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
    candidates[2] = [candidates[2] stringByAppendingPathComponent:@"Frameworks/WhaleSimConfig.plist"];
    candidates[3] = [[NSBundle mainBundle] pathForResource:@"WhaleSimConfig" ofType:@"plist"];
    for (int i = 0; i < 4; ++i) {
        NSString* p = candidates[i];
        if (p && [[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
    }
    return nil;
}

__attribute__((constructor))
static void WhaleSimInstall(void) {
    @autoreleasepool {
        NSString* path = WhaleSimConfigPath();
        if (!path) return;
        if (WhaleSimConfigParseFile(path.UTF8String, &g_whaleSimConfig) != 0 || !g_whaleSimConfig.enabled) {
            return;
        }

        Class processInfo = [NSProcessInfo class];
        Method m1 = class_getInstanceMethod(processInfo, @selector(operatingSystemVersion));
        Method m2 = class_getInstanceMethod(processInfo, @selector(operatingSystemVersionString));
        Method m3 = class_getInstanceMethod(processInfo, @selector(isOperatingSystemAtLeastVersion:));
        if (m1) g_origOSVersion = method_setImplementation(m1, (IMP)WhaleSimOSVersion);
        if (m2) g_origOSVersionString = method_setImplementation(m2, (IMP)WhaleSimOSVersionString);
        if (m3) g_origAtLeast = method_setImplementation(m3, (IMP)WhaleSimAtLeast);

        Class device = NSClassFromString(@"UIDevice");
        Method mv = class_getInstanceMethod(device, @selector(systemVersion));
        Method mm = class_getInstanceMethod(device, @selector(model));
        Method mn = class_getInstanceMethod(device, @selector(name));
        if (mv) g_origSystemVersion = method_setImplementation(mv, (IMP)WhaleSimSystemVersion);
        if (g_whaleSimConfig.model[0] && mm) g_origModel = method_setImplementation(mm, (IMP)WhaleSimModel);
        if (g_whaleSimConfig.device_name[0] && mn) g_origName = method_setImplementation(mn, (IMP)WhaleSimDeviceName);

        NSLog(@"[WhaleSim] enabled version=%s build=%s model=%s",
              g_whaleSimConfig.version, g_whaleSimConfig.build, g_whaleSimConfig.model);
    }
}
