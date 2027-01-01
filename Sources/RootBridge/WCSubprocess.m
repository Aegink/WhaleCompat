//
//  WCSubprocess.m
//  WhaleCompat
//

#import "WCSubprocess.h"

#import <spawn.h>
#import <sys/wait.h>
#import <sys/stat.h>
#import <signal.h>
#import <errno.h>
#import <mach-o/loader.h>
#import <mach-o/fat.h>

#define WC_POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1

extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t *__restrict attr,
                                          uid_t uid,
                                          uint32_t flags);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t *__restrict attr,
                                              uid_t uid);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t *__restrict attr,
                                              gid_t gid);

@implementation WCCancelToken {
    pid_t _pid;
    BOOL _cancelled;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pid = -1;
        _cancelled = NO;
    }
    return self;
}

- (BOOL)cancelled {
    @synchronized (self) {
        return _cancelled;
    }
}

- (pid_t)pid {
    @synchronized (self) {
        return _pid;
    }
}

- (void)setPid:(pid_t)pid {
    @synchronized (self) {
        _pid = pid;
    }
}

- (void)cancel {
    pid_t pid;
    @synchronized (self) {
        if (_cancelled) return;
        _cancelled = YES;
        pid = _pid;
    }

    if (pid > 0) {
        // POSIX_SPAWN_SETPGROUP makes the child a group leader with pgid == pid.
        kill(-pid, SIGTERM);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            kill(-pid, SIGKILL);
        });
    }
}

@end

@implementation WCSubprocessResult

- (instancetype)initWithExitCode:(int)exitCode
                          stdout:(NSString *)stdout
                           stderr:(NSString *)stderr
                        timedOut:(BOOL)timedOut
                    spawnFailed:(BOOL)spawnFailed
                     spawnError:(int)spawnError {
    self = [super init];
    if (self) {
        _exitCode = exitCode;
        _stdout = [stdout copy] ?: @"";
        _stderr = [stderr copy] ?: @"";
        _timedOut = timedOut;
        _spawnFailed = spawnFailed;
        _spawnError = spawnError;
    }
    return self;
}

@end

@implementation WCSubprocess

+ (WCSubprocessResult *)runExecutable:(NSString *)path
                           arguments:(NSArray<NSString *> *)arguments
                        rootPersona:(BOOL)rootPersona
                             timeout:(NSTimeInterval)timeout
                         environment:(NSDictionary<NSString *, NSString *> *)environment
                            onOutput:(WCSubprocessOutputHandler)onOutput
                   cancellationToken:(WCCancelToken *)cancellationToken {
    if (path.length == 0) {
        return [[WCSubprocessResult alloc] initWithExitCode:-200
                                                   stdout:@""
                                                    stderr:@"empty executable path"
                                                 timedOut:NO
                                             spawnFailed:YES
                                              spawnError:ENOENT];
    }

    NSMutableArray<NSString *> *argv = [NSMutableArray arrayWithObject:path];
    if (arguments) [argv addObjectsFromArray:arguments];

    char **argvC = calloc(argv.count + 1, sizeof(char *));
    if (!argvC) {
        return [[WCSubprocessResult alloc] initWithExitCode:-200
                                                   stdout:@""
                                                    stderr:@"out of memory"
                                                 timedOut:NO
                                             spawnFailed:YES
                                              spawnError:ENOMEM];
    }
    for (NSUInteger i = 0; i < argv.count; i++) {
        argvC[i] = strdup(argv[i].UTF8String ?: "");
    }
    argvC[argv.count] = NULL;

    NSMutableDictionary<NSString *, NSString *> *env =
        [NSProcessInfo.processInfo.environment mutableCopy] ?: [NSMutableDictionary dictionary];
    if (environment) [env addEntriesFromDictionary:environment];

    char **envpC = calloc(env.count + 1, sizeof(char *));
    if (!envpC) {
        for (NSUInteger i = 0; i < argv.count; i++) free(argvC[i]);
        free(argvC);
        return [[WCSubprocessResult alloc] initWithExitCode:-200
                                                   stdout:@""
                                                    stderr:@"out of memory"
                                                 timedOut:NO
                                             spawnFailed:YES
                                              spawnError:ENOMEM];
    }
    NSUInteger envIndex = 0;
    for (NSString *key in env) {
        NSString *entry = [NSString stringWithFormat:@"%@=%@", key, env[key] ?: @""];
        envpC[envIndex++] = strdup(entry.UTF8String ?: "");
    }
    envpC[env.count] = NULL;

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);

    // Exact persona sequence from TrollStore Shared/TSUtil.m spawnRoot().
    if (rootPersona) {
        posix_spawnattr_set_persona_np(&attr, 99, WC_POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
        posix_spawnattr_set_persona_uid_np(&attr, 0);
        posix_spawnattr_set_persona_gid_np(&attr, 0);
    }

    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
    posix_spawnattr_setpgroup(&attr, 0);

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);

    int outPipe[2] = {-1, -1};
    int errPipe[2] = {-1, -1};
    BOOL outPipeOK = pipe(outPipe) == 0;
    BOOL errPipeOK = pipe(errPipe) == 0;

    if (outPipeOK) {
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO);
        posix_spawn_file_actions_addclose(&actions, outPipe[0]);
    }
    if (errPipeOK) {
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO);
        posix_spawn_file_actions_addclose(&actions, errPipe[0]);
    }

    pid_t pid = -1;
    int spawnError = posix_spawn(&pid, path.fileSystemRepresentation, &actions, &attr,
                                 argvC, envpC);

    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);

    for (NSUInteger i = 0; i < argv.count; i++) free(argvC[i]);
    free(argvC);
    for (NSUInteger i = 0; i < env.count; i++) free(envpC[i]);
    free(envpC);

    if (outPipeOK) close(outPipe[1]);
    if (errPipeOK) close(errPipe[1]);

    if (spawnError != 0) {
        if (outPipeOK) close(outPipe[0]);
        if (errPipeOK) close(errPipe[0]);
        if (cancellationToken) cancellationToken.pid = -1;
        NSString *error = [NSString stringWithFormat:@"posix_spawn failed: %s (%d)",
                                                      strerror(spawnError), spawnError];
        return [[WCSubprocessResult alloc] initWithExitCode:-spawnError
                                                   stdout:@""
                                                    stderr:error
                                                 timedOut:NO
                                             spawnFailed:YES
                                              spawnError:spawnError];
    }

    if (cancellationToken) {
        cancellationToken.pid = pid;
        if (cancellationToken.cancelled) [cancellationToken cancel];
    }

    NSMutableData *stdoutData = [NSMutableData data];
    NSMutableData *stderrData = [NSMutableData data];
    NSMutableData *stdoutLineBuffer = [NSMutableData data];
    NSMutableData *stderrLineBuffer = [NSMutableData data];

    dispatch_queue_t readerQueue = dispatch_queue_create("com.whalecompat.subprocess-reader",
                                                          DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t stdoutDone = dispatch_semaphore_create(0);
    dispatch_semaphore_t stderrDone = dispatch_semaphore_create(0);

    __weak typeof(self) weakSelf = self;
    void (^consume)(NSMutableData *, NSMutableData *, dispatch_data_t, dispatch_semaphore_t) =
        ^(NSMutableData *fullData, NSMutableData *lineBuffer, dispatch_data_t data,
          dispatch_semaphore_t doneSemaphore) {
        if (data) {
            NSMutableData *chunkBuffer = [NSMutableData data];
            dispatch_data_apply(data, ^bool(dispatch_data_t region, size_t offset, const void *buffer, size_t size) {
                [chunkBuffer appendBytes:buffer length:size];
                return true;
            });
            NSData *chunk = [chunkBuffer copy];
            [fullData appendData:chunk];
            [lineBuffer appendData:chunk];

            NSData *newline = [NSData dataWithBytes:"\n" length:1];
            NSRange found;
            while ((found = [lineBuffer rangeOfData:newline
                                            options:0
                                              range:NSMakeRange(0, lineBuffer.length)]).location != NSNotFound) {
                NSData *lineData = [lineBuffer subdataWithRange:NSMakeRange(0, found.location)];
                NSString *line = [[NSString alloc] initWithData:lineData
                                                        encoding:NSUTF8StringEncoding];
                if (!line) {
                    line = [[NSString alloc] initWithData:lineData
                                                encoding:NSISOLatin1StringEncoding];
                }
                if (line) {
                    if (onOutput) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            onOutput(line);
                        });
                    }
                }
                [lineBuffer replaceBytesInRange:NSMakeRange(0, found.location + 1)
                                      withBytes:NULL
                                         length:0];
            }
        }
        if (data == nil) {
            if (lineBuffer.length > 0) {
                NSString *line = [[NSString alloc] initWithData:lineBuffer
                                                        encoding:NSUTF8StringEncoding];
                if (!line) {
                    line = [[NSString alloc] initWithData:lineBuffer
                                                encoding:NSISOLatin1StringEncoding];
                }
                if (line && onOutput) {
                    dispatch_async(dispatch_get_main_queue(), ^{ onOutput(line); });
                }
            }
            dispatch_semaphore_signal(doneSemaphore);
        }
    };

    if (outPipeOK) {
        int outFD = outPipe[0];
        dispatch_io_t io = dispatch_io_create(DISPATCH_IO_STREAM, outFD, readerQueue, ^(int error) {
            close(outFD);
        });
        dispatch_io_read(io, 0, SIZE_MAX, readerQueue, ^(bool done, dispatch_data_t data, int error) {
            consume(stdoutData, stdoutLineBuffer, data, stdoutDone);
            if (done) {
                dispatch_io_close(io, 0);
            }
        });
    } else {
        dispatch_semaphore_signal(stdoutDone);
    }

    if (errPipeOK) {
        int errFD = errPipe[0];
        dispatch_io_t io = dispatch_io_create(DISPATCH_IO_STREAM, errFD, readerQueue, ^(int error) {
            close(errFD);
        });
        dispatch_io_read(io, 0, SIZE_MAX, readerQueue, ^(bool done, dispatch_data_t data, int error) {
            consume(stderrData, stderrLineBuffer, data, stderrDone);
            if (done) {
                dispatch_io_close(io, 0);
            }
        });
    } else {
        dispatch_semaphore_signal(stderrDone);
    }

    __block BOOL timedOut = NO;
    __block BOOL finished = NO;
    dispatch_source_t timer = nil;
    if (timeout > 0) {
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)),
                                  DISPATCH_TIME_FOREVER, 0);
        dispatch_source_set_event_handler(timer, ^{
            if (!finished) {
                timedOut = YES;
                [cancellationToken cancel];
            }
        });
        dispatch_resume(timer);
    }

    int status = 0;
    pid_t waited = -1;
    do {
        waited = waitpid(pid, &status, 0);
    } while (waited == -1 && errno == EINTR);

    finished = YES;
    if (timer) {
        dispatch_source_cancel(timer);
    }

    // Give dispatch_io readers a moment to deliver EOF and flush buffers.
    dispatch_semaphore_wait(stdoutDone, dispatch_time(DISPATCH_TIME_NOW, 2.0 * NSEC_PER_SEC));
    dispatch_semaphore_wait(stderrDone, dispatch_time(DISPATCH_TIME_NOW, 2.0 * NSEC_PER_SEC));

    int exitCode;
    if (waited == -1) {
        exitCode = -222;
    } else if (WIFEXITED(status)) {
        exitCode = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        exitCode = 128 + WTERMSIG(status);
    } else {
        exitCode = -200;
    }

    NSString *stdout = [[NSString alloc] initWithData:stdoutData encoding:NSUTF8StringEncoding];
    if (!stdout) {
        stdout = [[NSString alloc] initWithData:stdoutData encoding:NSISOLatin1StringEncoding] ?: @"";
    }
    NSString *stderr = [[NSString alloc] initWithData:stderrData encoding:NSUTF8StringEncoding];
    if (!stderr) {
        stderr = [[NSString alloc] initWithData:stderrData encoding:NSISOLatin1StringEncoding] ?: @"";
    }

    if (cancellationToken) cancellationToken.pid = -1;

    return [[WCSubprocessResult alloc] initWithExitCode:exitCode
                                               stdout:stdout
                                                stderr:stderr
                                             timedOut:timedOut
                                         spawnFailed:NO
                                          spawnError:0];
}

#pragma mark - Mach-O minimum OS parsing

static uint32_t WCReadUInt32(const uint8_t *p, BOOL swap);

static uint32_t WCCryptidForThinSlice(const uint8_t *base, NSUInteger size) {
    if (size < sizeof(struct mach_header_64)) return 0;

    uint32_t magic = WCReadUInt32(base, NO);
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

    uint32_t ncmds = WCReadUInt32(base + 16, swap);
    uint32_t sizeofcmds = WCReadUInt32(base + 20, swap);
    NSUInteger commandsEnd = headerSize + sizeofcmds;
    if (commandsEnd > size) return 0;

    NSUInteger offset = headerSize;
    for (uint32_t i = 0; i < ncmds && offset + 8 <= commandsEnd; i++) {
        uint32_t cmd = WCReadUInt32(base + offset, swap);
        uint32_t cmdSize = WCReadUInt32(base + offset + 4, swap);
        if (cmdSize < 8 || offset + cmdSize > commandsEnd) break;

        if ((cmd == LC_ENCRYPTION_INFO_64 && cmdSize >= 24) ||
            (cmd == LC_ENCRYPTION_INFO && cmdSize >= 20)) {
            return WCReadUInt32(base + offset + 16, swap);
        }
        offset += cmdSize;
    }
    return 0;
}

+ (BOOL)isEncryptedMachOAtPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path
                                          options:NSDataReadingMappedIfSafe
                                            error:nil];
    if (!data || data.length < sizeof(struct fat_header)) return NO;

    const uint8_t *bytes = data.bytes;
    uint32_t magic = WCReadUInt32(bytes, NO);
    if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
        BOOL bigEndian = (magic == FAT_MAGIC);
        uint32_t count = WCReadUInt32(bytes + 4, bigEndian);
        NSUInteger archOffset = sizeof(struct fat_header);
        for (uint32_t i = 0; i < count && archOffset + sizeof(struct fat_arch) <= data.length; i++) {
            uint32_t sliceOffset = WCReadUInt32(bytes + archOffset + 8, bigEndian);
            uint32_t sliceSize = WCReadUInt32(bytes + archOffset + 12, bigEndian);
            if (sliceOffset + sliceSize <= data.length &&
                WCCryptidForThinSlice(bytes + sliceOffset, sliceSize) != 0) {
                return YES;
            }
            archOffset += sizeof(struct fat_arch);
        }
        return NO;
    }

    return WCCryptidForThinSlice(bytes, data.length) != 0;
}

static uint32_t WCReadUInt32(const uint8_t *p, BOOL swap) {
    uint32_t value;
    memcpy(&value, p, sizeof(value));
    return swap ? CFSwapInt32(value) : value;
}

static BOOL WCParseMachOSlice(NSData *data, NSUInteger offset, NSUInteger size,
                              uint32_t *outMinOS) {
    if (!data || size < sizeof(struct mach_header_64) || offset + size > data.length) {
        return NO;
    }

    const uint8_t *base = (const uint8_t *)data.bytes + offset;
    uint32_t magic = WCReadUInt32(base, NO);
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
        return NO;
    }

    uint32_t ncmds;
    uint32_t sizeofcmds;
    NSUInteger headerSize = is64 ? sizeof(struct mach_header_64) : sizeof(struct mach_header);

    if (size < headerSize + 8) return NO;
    ncmds = WCReadUInt32(base + 16, swap);
    sizeofcmds = WCReadUInt32(base + 20, swap);

    if (offset + headerSize + sizeofcmds > offset + size) return NO;

    NSUInteger commandOffset = headerSize;
    uint32_t found = 0;

    NSUInteger commandsEnd = headerSize + sizeofcmds;
    for (uint32_t i = 0; i < ncmds && commandOffset + 8 <= commandsEnd; i++) {
        const uint8_t *cmd = base + commandOffset;
        uint32_t cmdType = WCReadUInt32(cmd, swap);
        uint32_t cmdSize = WCReadUInt32(cmd + 4, swap);

        if (cmdSize < 8 || commandOffset + cmdSize > commandsEnd) break;

        if (cmdType == LC_VERSION_MIN_IPHONEOS && cmdSize >= 16) {
            uint32_t version = WCReadUInt32(cmd + 8, swap);
            if (version > found) found = version;
        } else if (cmdType == LC_BUILD_VERSION && cmdSize >= 20) {
            // struct build_version_command: cmd, cmdsize, platform, minos, sdk, ntools
            uint32_t version = WCReadUInt32(cmd + 12, swap);
            if (version > found) found = version;
        }

        commandOffset += cmdSize;
    }

    if (found == 0) return NO;
    *outMinOS = found;
    return YES;
}

+ (nullable NSString *)minimumOSVersionForMachOAtPath:(NSString *)path
                                                error:(NSError * _Nullable * _Nullable)error {
    NSData *data = [NSData dataWithContentsOfFile:path
                                          options:NSDataReadingMappedIfSafe
                                            error:error];
    if (!data) return nil;

    if (data.length < sizeof(struct fat_header)) {
        if (error) {
            *error = [NSError errorWithDomain:@"WCSubprocess" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: @"file is too small to be a Mach-O"}];
        }
        return nil;
    }

    const uint8_t *bytes = data.bytes;
    uint32_t magic = WCReadUInt32(bytes, NO);
    uint32_t maxVersion = 0;

    if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
        BOOL bigEndian = (magic == FAT_MAGIC);
        uint32_t archCount = WCReadUInt32(bytes + 4, bigEndian);
        NSUInteger archOffset = sizeof(struct fat_header);

        for (uint32_t i = 0; i < archCount && archOffset + sizeof(struct fat_arch) <= data.length; i++) {
            uint32_t sliceOffset = WCReadUInt32(bytes + archOffset + 8, bigEndian);
            uint32_t sliceSize = WCReadUInt32(bytes + archOffset + 12, bigEndian);
            uint32_t sliceVersion = 0;
            if (WCParseMachOSlice(data, sliceOffset, sliceSize, &sliceVersion)) {
                maxVersion = MAX(maxVersion, sliceVersion);
            }
            archOffset += sizeof(struct fat_arch);
        }
    } else {
        uint32_t version = 0;
        if (WCParseMachOSlice(data, 0, data.length, &version)) {
            maxVersion = version;
        }
    }

    if (maxVersion == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"WCSubprocess" code:2
                                       userInfo:@{NSLocalizedDescriptionKey: @"no LC_VERSION_MIN_IPHONEOS or LC_BUILD_VERSION found"}];
        }
        return nil;
    }

    uint32_t major = (maxVersion >> 16) & 0xFFFF;
    uint32_t minor = (maxVersion >> 8) & 0xFF;
    uint32_t patch = maxVersion & 0xFF;
    if (patch == 0) {
        return [NSString stringWithFormat:@"%u.%u", major, minor];
    }
    return [NSString stringWithFormat:@"%u.%u.%u", major, minor, patch];
}

+ (NSComparisonResult)compareVersion:(NSString *)a toVersion:(NSString *)b {
    NSArray<NSString *> *aParts = [a componentsSeparatedByString:@"."];
    NSArray<NSString *> *bParts = [b componentsSeparatedByString:@"."];
    NSUInteger count = MAX(aParts.count, bParts.count);

    for (NSUInteger i = 0; i < count; i++) {
        NSInteger av = i < aParts.count ? aParts[i].integerValue : 0;
        NSInteger bv = i < bParts.count ? bParts[i].integerValue : 0;
        if (av < bv) return NSOrderedAscending;
        if (av > bv) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

@end
