//
//  WCInstallHelperExtra.m
//  WhaleCompat
//
//  WhaleCompat-specific helper commands.  The official TrollStore 2.1.1
//  RootHelper entry point is compiled with -Dmain=trollstore_root_main and
//  forwarded to for install/uninstall/refresh/etc.
//

#import "WCInstallHelperExtra.h"
#import "WCZipWriter.h"
#import "WCCommandFilter.h"

#import <mach-o/loader.h>
#import <mach-o/fat.h>
#import <sys/stat.h>
#import <unistd.h>

const int WCHelperAppNotFoundExitCode = 201;
const int WCHelperEncryptedExitCode = 180;
const int WCHelperUnsupportedCommandExitCode = 204;

extern int trollstore_root_main(int argc, char *argv[], char *envp[]);

static NSString *const WCHelperAPIVersion = @"1";
static NSString *const WCBaseUpstream = @"TrollStore-RootHelper-2.1.1";
static NSString *const WCUpstreamCommit = @"88424f683b2a08f34a3f88985f790f97d84ce1df";

#pragma mark - JSON and small utilities

static void WCPrintJSON(id object) {
    if (![NSJSONSerialization isValidJSONObject:object]) {
        printf("{\"ok\":false,\"error\":\"invalid json object\"}\n");
        return;
    }
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                    options:0
                                                      error:&error];
    if (!data) {
        printf("{\"ok\":false,\"error\":\"json serialization failed\"}\n");
        return;
    }
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
}

static NSString *WCStringFromCString(const char *cString) {
    return [NSString stringWithUTF8String:cString ?: ""] ?: @"";
}

static uint32_t WCRead32(const uint8_t *p, BOOL swap) {
    uint32_t value;
    memcpy(&value, p, sizeof(value));
    return swap ? CFSwapInt32(value) : value;
}

static BOOL WCPathIsHiddenOrInternal(NSString *name) {
    if (name.length == 0) return YES;
    if ([name hasPrefix:@"."] || [name hasPrefix:@"_"]) return YES;
    if ([name isEqualToString:@"_TrollStore"] ||
        [name isEqualToString:@"_TrollStoreLite"]) {
        return YES;
    }
    return NO;
}

#pragma mark - Mach-O cryptid detection

static uint32_t WCCryptidForThinSlice(NSData *data, NSUInteger offset, NSUInteger size) {
    if (!data || size < sizeof(struct mach_header_64) || offset + size > data.length) {
        return 0;
    }

    const uint8_t *base = (const uint8_t *)data.bytes + offset;
    uint32_t magic = WCRead32(base, NO);
    BOOL is64 = NO;
    BOOL swap = NO;

    if (magic == MH_MAGIC) {
        is64 = NO;
    } else if (magic == MH_CIGAM) {
        is64 = NO;
        swap = YES;
    } else if (magic == MH_MAGIC_64) {
        is64 = YES;
    } else if (magic == MH_CIGAM_64) {
        is64 = YES;
        swap = YES;
    } else {
        return 0;
    }

    NSUInteger headerSize = is64 ? sizeof(struct mach_header_64) : sizeof(struct mach_header);
    if (size < headerSize + 8) return 0;

    uint32_t ncmds = WCRead32(base + 16, swap);
    uint32_t sizeofcmds = WCRead32(base + 20, swap);
    NSUInteger commandsEnd = headerSize + sizeofcmds;
    if (commandsEnd > size) return 0;

    NSUInteger commandOffset = headerSize;
    for (uint32_t i = 0; i < ncmds && commandOffset + 8 <= commandsEnd; i++) {
        const uint8_t *cmd = base + commandOffset;
        uint32_t cmdType = WCRead32(cmd, swap);
        uint32_t cmdSize = WCRead32(cmd + 4, swap);
        if (cmdSize < 8 || commandOffset + cmdSize > commandsEnd) break;

        if ((cmdType == LC_ENCRYPTION_INFO_64 && cmdSize >= 24) ||
            (cmdType == LC_ENCRYPTION_INFO && cmdSize >= 20)) {
            // struct encryption_info_command: cryptoff/cryptsize/cryptid/pad.
            uint32_t cryptid = WCRead32(cmd + 16, swap);
            if (cryptid != 0) return cryptid;
        }

        commandOffset += cmdSize;
    }

    return 0;
}

static uint32_t WCCryptidForMachOData(NSData *data) {
    if (data.length < sizeof(struct fat_header)) {
        return WCCryptidForThinSlice(data, 0, data.length);
    }

    const uint8_t *bytes = data.bytes;
    uint32_t magic = WCRead32(bytes, NO);

    if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
        BOOL bigEndian = (magic == FAT_MAGIC);
        uint32_t archCount = WCRead32(bytes + 4, bigEndian);
        NSUInteger archOffset = sizeof(struct fat_header);

        for (uint32_t i = 0; i < archCount &&
             archOffset + sizeof(struct fat_arch) <= data.length; i++) {
            uint32_t sliceOffset = WCRead32(bytes + archOffset + 8, bigEndian);
            uint32_t sliceSize = WCRead32(bytes + archOffset + 12, bigEndian);
            uint32_t cryptid = WCCryptidForThinSlice(data, sliceOffset, sliceSize);
            if (cryptid != 0) return cryptid;
            archOffset += sizeof(struct fat_arch);
        }
        return 0;
    }

    return WCCryptidForThinSlice(data, 0, data.length);
}

static BOOL WCFileIsEncryptedMachO(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path
                                          options:NSDataReadingMappedIfSafe
                                            error:nil];
    if (!data) return NO;
    return WCCryptidForMachOData(data) != 0;
}

static NSString *WCFirstEncryptedBinaryInApp(NSString *appPath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:appPath];
    for (NSString *relativePath in enumerator) {
        NSString *fullPath = [appPath stringByAppendingPathComponent:relativePath];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:fullPath isDirectory:&isDirectory] || isDirectory) continue;
        if (WCFileIsEncryptedMachO(fullPath)) return fullPath;
    }
    return nil;
}

#pragma mark - Installed app scanning

static unsigned long long WCDirectorySize(NSString *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:path];
    for (NSString *relative in enumerator) {
        NSString *full = [path stringByAppendingPathComponent:relative];
        NSError *error = nil;
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:&error];
        if (attrs && [attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
            total += [attrs[NSFileSize] unsignedLongLongValue];
        }
    }
    return total;
}

static BOOL WCIsTrollStoreApp(NSString *appPath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *containerPath = appPath.stringByDeletingLastPathComponent;
    NSArray<NSString *> *markers = @[@"_TrollStore", @"_TrollStoreLite"];
    for (NSString *marker in markers) {
        if ([fm fileExistsAtPath:[appPath stringByAppendingPathComponent:marker]]) return YES;
        if ([fm fileExistsAtPath:[containerPath stringByAppendingPathComponent:marker]]) return YES;
    }
    return NO;
}

static BOOL WCIsSystemAppPath(NSString *path) {
    // Fail-closed: only standard /var/containers user app bundles count as user apps.
    // /Applications, /System/Applications, /private/preboot, cryptex paths and unknown paths are protected.
    if (path.length == 0) return YES;
    return !([path hasPrefix:@"/private/var/containers/"] || [path hasPrefix:@"/var/containers/"]);
}

static NSDictionary *WCAppRecordFromBundle(NSString *appPath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *infoPath = [appPath stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:infoPath];
    if (![info isKindOfClass:[NSDictionary class]]) return nil;

    NSString *bundleId = info[@"CFBundleIdentifier"];
    if (![bundleId isKindOfClass:[NSString class]] || bundleId.length == 0) return nil;

    NSString *name = info[@"CFBundleDisplayName"];
    if (![name isKindOfClass:[NSString class]] || name.length == 0) {
        name = info[@"CFBundleName"];
    }
    if (![name isKindOfClass:[NSString class]] || name.length == 0) {
        name = bundleId;
    }

    NSString *version = info[@"CFBundleShortVersionString"];
    if (![version isKindOfClass:[NSString class]]) version = @"";
    NSString *build = info[@"CFBundleVersion"];
    if (![build isKindOfClass:[NSString class]]) build = @"";
    NSString *minOS = info[@"MinimumOSVersion"];
    if (![minOS isKindOfClass:[NSString class]]) minOS = @"";

    NSString *executableName = info[@"CFBundleExecutable"];
    BOOL encrypted = NO;
    if ([executableName isKindOfClass:[NSString class]] && executableName.length > 0) {
        NSString *executablePath = [appPath stringByAppendingPathComponent:executableName];
        encrypted = WCFileIsEncryptedMachO(executablePath);
    }

    unsigned long long sizeBytes = WCDirectorySize(appPath);
    BOOL isSystem = WCIsSystemAppPath(appPath);

    return @{
        @"bundleId": bundleId,
        @"name": name,
        @"version": version,
        @"build": build,
        @"path": appPath,
        @"minOS": minOS,
        @"isTrollStore": @(WCIsTrollStoreApp(appPath)),
        @"isEncrypted": @(encrypted),
        @"isSystem": @(isSystem),
        @"sizeBytes": @(sizeBytes)
    };
}

static void WCAddAppsInDirectory(NSString *directory, BOOL directAppBundles,
                                 NSMutableArray<NSDictionary *> *records,
                                 NSMutableSet<NSString *> *seenBundleIds) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:directory error:&error];
    if (!entries) return;

    for (NSString *entry in entries) {
        if (WCPathIsHiddenOrInternal(entry)) continue;
        NSString *fullPath = [directory stringByAppendingPathComponent:entry];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:fullPath isDirectory:&isDirectory] || !isDirectory) continue;

        if (directAppBundles) {
            if (![entry hasSuffix:@".app"]) continue;
            NSDictionary *record = WCAppRecordFromBundle(fullPath);
            if (record && ![seenBundleIds containsObject:record[@"bundleId"]]) {
                [seenBundleIds addObject:record[@"bundleId"]];
                [records addObject:record];
            }
        } else {
            // User container layout: /var/containers/Bundle/Application/<UUID>/<App>.app
            WCAddAppsInDirectory(fullPath, YES, records, seenBundleIds);
        }
    }
}

static NSArray<NSDictionary *> *WCCollectInstalledApps(void) {
    NSMutableArray<NSDictionary *> *records = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // User-installed app containers.
    WCAddAppsInDirectory(@"/var/containers/Bundle/Application", NO, records, seen);

    // System applications and common rootless stashes.
    WCAddAppsInDirectory(@"/Applications", YES, records, seen);
    WCAddAppsInDirectory(@"/private/var/stash/Applications", YES, records, seen);

    NSSortDescriptor *nameSort = [NSSortDescriptor sortDescriptorWithKey:@"name"
                                                               ascending:YES
                                                                selector:@selector(localizedCaseInsensitiveCompare:)];
    NSSortDescriptor *idSort = [NSSortDescriptor sortDescriptorWithKey:@"bundleId"
                                                             ascending:YES];
    return [records sortedArrayUsingDescriptors:@[nameSort, idSort]];
}

static NSString *WCFindAppPathForBundleId(NSString *bundleId) {
    for (NSDictionary *record in WCCollectInstalledApps()) {
        if ([record[@"bundleId"] isEqualToString:bundleId]) {
            return record[@"path"];
        }
    }
    return nil;
}

#pragma mark - Commands

static int WCVersion(void) {
    WCPrintJSON(@{
        @"helperApi": @(1),
        @"base": WCBaseUpstream,
        @"upstreamCommit": WCUpstreamCommit
    });
    return 0;
}

static int WCSelfTest(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL canReadBundles = [fm contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil] != nil;
    BOOL canReadApplications = [fm contentsOfDirectoryAtPath:@"/Applications" error:nil] != nil;
    BOOL canReadDataContainers = [fm contentsOfDirectoryAtPath:@"/var/mobile/Containers/Data/Application" error:nil] != nil;

    int officialProbe = -999;
    @try {
        char *probeArgv[] = {(char *)"install", NULL};
        officialProbe = trollstore_root_main(2, probeArgv, NULL);
    } @catch (NSException *exception) {
        officialProbe = -1000;
    }

    WCPrintJSON(@{
        @"ok": @YES,
        @"helperApi": @1,
        @"uid": @(getuid()),
        @"gid": @(getgid()),
        @"isRoot": @(getuid() == 0),
        @"canReadBundleApplications": @(canReadBundles),
        @"canReadApplications": @(canReadApplications),
        @"canReadDataContainers": @(canReadDataContainers),
        @"officialInstallMissingArgsExitCode": @(officialProbe),
        @"officialMainSymbol": @"trollstore_root_main"
    });
    return 0;
}

static int WCListInstalled(void) {
    NSArray *apps = WCCollectInstalledApps();
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:apps
                                                    options:0
                                                      error:&error];
    if (!data) {
        WCPrintJSON(@[@{@"ok": @NO, @"error": error.localizedDescription ?: @"list serialization failed"}]);
        return WCHelperAppNotFoundExitCode;
    }
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    return 0;
}

static int WCExtract(NSString *bundleId, NSString *outputPath) {
    if (bundleId.length == 0 || outputPath.length == 0) {
        WCPrintJSON(@{@"ok": @NO, @"code": @(WCHelperAppNotFoundExitCode),
                      @"error": @"usage: extract <bundleId> <outIpaPath>"});
        return WCHelperAppNotFoundExitCode;
    }

    NSString *appPath = WCFindAppPathForBundleId(bundleId);
    if (!appPath) {
        WCPrintJSON(@{@"ok": @NO, @"code": @(WCHelperAppNotFoundExitCode),
                      @"error": [NSString stringWithFormat:@"app not found: %@", bundleId]});
        return WCHelperAppNotFoundExitCode;
    }

    NSString *encryptedBinary = WCFirstEncryptedBinaryInApp(appPath);
    if (encryptedBinary) {
        WCPrintJSON(@{
            @"ok": @NO,
            @"code": @(WCHelperEncryptedExitCode),
            @"error": @"FairPlay-encrypted Mach-O found; extraction is refused",
            @"encryptedPath": encryptedBinary
        });
        return WCHelperEncryptedExitCode;
    }

    NSFileManager *fm = [NSFileManager defaultManager];

    // The C allowlist already requires an absolute .ipa path without ".."
    // segments.  Explicitly create its parent and refuse an existing directory
    // before the ZIP writer removes/replaces the destination.
    NSString *outputParent = outputPath.stringByDeletingLastPathComponent;
    NSError *parentError = nil;
    if (![fm createDirectoryAtPath:outputParent
       withIntermediateDirectories:YES
                        attributes:nil
                             error:&parentError]) {
        WCPrintJSON(@{@"ok": @NO, @"code": @202,
                      @"error": parentError.localizedDescription ?: @"create output directory failed"});
        return 202;
    }

    BOOL outputIsDirectory = NO;
    if ([fm fileExistsAtPath:outputPath isDirectory:&outputIsDirectory] && outputIsDirectory) {
        WCPrintJSON(@{@"ok": @NO, @"code": @202,
                      @"error": @"output path is an existing directory"});
        return 202;
    }

    NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
    NSString *payloadDir = [tempRoot stringByAppendingPathComponent:@"Payload"];
    NSString *appName = appPath.lastPathComponent;
    NSString *destApp = [payloadDir stringByAppendingPathComponent:appName];

    NSError *error = nil;
    if (![fm createDirectoryAtPath:payloadDir withIntermediateDirectories:YES attributes:nil error:&error]) {
        [fm removeItemAtPath:tempRoot error:nil];
        WCPrintJSON(@{@"ok": @NO, @"code": @202, @"error": error.localizedDescription ?: @"create payload failed"});
        return 202;
    }

    if (![fm copyItemAtPath:appPath toPath:destApp error:&error]) {
        [fm removeItemAtPath:tempRoot error:nil];
        WCPrintJSON(@{@"ok": @NO, @"code": @202, @"error": error.localizedDescription ?: @"copy app failed"});
        return 202;
    }

    BOOL zipOK = [WCZipWriter writeStoreZipFromDirectory:tempRoot
                                              outputPath:outputPath
                                                   error:&error];
    [fm removeItemAtPath:tempRoot error:nil];

    if (!zipOK || ![fm fileExistsAtPath:outputPath]) {
        WCPrintJSON(@{@"ok": @NO, @"code": @203,
                      @"error": error.localizedDescription ?: @"zip failed"});
        return 203;
    }

    NSDictionary *attrs = [fm attributesOfItemAtPath:outputPath error:nil];
    WCPrintJSON(@{
        @"ok": @YES,
        @"path": outputPath,
        @"sizeBytes": @([attrs[NSFileSize] unsignedLongLongValue])
    });
    return 0;
}

int main(int argc, char *argv[], char *envp[]) {
    @autoreleasepool {
        // Security boundary: validate the complete argv before dispatching
        // any WhaleCompat command or reaching the official TrollStore main.
        // There is deliberately no default fallthrough to
        // trollstore_root_main().
        char filterError[256] = {0};
        int filterCode = wc_helper_filter_argv(
            argc,
            (const char *const *)argv,
            filterError,
            sizeof(filterError)
        );
        if (filterCode != 0) {
            NSString *reason = WCStringFromCString(filterError);
            NSString *message = [NSString stringWithFormat:
                @"unsupported or disallowed helper command (allowlist only): %@",
                reason.length ? reason : @"invalid argv"];
            fprintf(stderr, "%s\n", message.UTF8String ?: "helper command rejected");
            WCPrintJSON(@{
                @"ok": @NO,
                @"code": @(filterCode),
                @"error": message
            });
            return filterCode;
        }

        NSString *command = WCStringFromCString(argv[1]);
        if ([command isEqualToString:@"version"]) {
            return WCVersion();
        }
        if ([command isEqualToString:@"selftest"]) {
            return WCSelfTest();
        }
        if ([command isEqualToString:@"list-installed"]) {
            return WCListInstalled();
        }
        if ([command isEqualToString:@"extract"]) {
            return WCExtract(WCStringFromCString(argv[2]),
                             WCStringFromCString(argv[3]));
        }
        if ([command isEqualToString:@"install"]) {
            // Official installApp immutable-bundle and URL-scheme stripping
            // behavior remains untouched in the vendored RootHelper source.
            return trollstore_root_main(argc, argv, envp);
        }

        // Unreachable for inputs accepted by WCCommandFilter.h.  Keep an
        // explicit safe fallback rather than forwarding unknown commands.
        WCPrintJSON(@{
            @"ok": @NO,
            @"code": @(WCHelperUnsupportedCommandExitCode),
            @"error": @"unsupported or disallowed helper command (allowlist only)"
        });
        return WCHelperUnsupportedCommandExitCode;
    }
}
