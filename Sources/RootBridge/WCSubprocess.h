//
//  WCSubprocess.h
//  WhaleCompat
//
//  RootBridge process execution.  The persona/uid/gid sequence mirrors the
//  pinned TrollStore 2.1.1 Shared/TSUtil.m spawnRoot() implementation:
//
//      posix_spawnattr_set_persona_np(&attr, 99, 1);
//      posix_spawnattr_set_persona_uid_np(&attr, 0);
//      posix_spawnattr_set_persona_gid_np(&attr, 0);
//

#import <Foundation/Foundation.h>

#ifdef stdout
#undef stdout
#endif
#ifdef stderr
#undef stderr
#endif

NS_ASSUME_NONNULL_BEGIN

typedef void (^WCSubprocessOutputHandler)(NSString *line);

/// Cancellation handle returned to Swift.  Cancellation kills the child's
/// process group: SIGTERM first, then SIGKILL after a short grace period.
@interface WCCancelToken : NSObject

@property (atomic, readonly) BOOL cancelled;
@property (atomic, assign) pid_t pid;

- (void)cancel;

@end

@interface WCSubprocessResult : NSObject

@property (nonatomic, readonly) int exitCode;
@property (nonatomic, readonly, copy) NSString *stdout;
@property (nonatomic, readonly, copy) NSString *stderr;
@property (nonatomic, readonly) BOOL timedOut;
@property (nonatomic, readonly) BOOL spawnFailed;
@property (nonatomic, readonly) int spawnError;

- (instancetype)initWithExitCode:(int)exitCode
                          stdout:(NSString *)stdout
                           stderr:(NSString *)stderr
                        timedOut:(BOOL)timedOut
                    spawnFailed:(BOOL)spawnFailed
                     spawnError:(int)spawnError;

@end

@interface WCSubprocess : NSObject

/// Run an executable and capture stdout/stderr.
///
/// - Parameters:
///   - path: absolute executable path.
///   - arguments: argv without the executable path.
///   - rootPersona: when YES, use persona 99 and uid/gid 0, matching TrollStore.
///   - timeout: maximum wall-clock duration; <= 0 means no timeout.
///   - environment: extra environment variables merged over the current
///     process environment.
///   - onOutput: optional line callback.  Called on an internal reader queue.
///   - cancellationToken: optional token used by runCommandAsync().
+ (WCSubprocessResult *)runExecutable:(NSString *)path
                           arguments:(NSArray<NSString *> *)arguments
                        rootPersona:(BOOL)rootPersona
                             timeout:(NSTimeInterval)timeout
                         environment:(nullable NSDictionary<NSString *, NSString *> *)environment
                            onOutput:(nullable WCSubprocessOutputHandler)onOutput
                   cancellationToken:(nullable WCCancelToken *)cancellationToken;

/// Read the highest LC_BUILD_VERSION / LC_VERSION_MIN_IPHONEOS minOS in a thin
/// or fat Mach-O.  Returns nil when the file is not a readable Mach-O.
+ (nullable NSString *)minimumOSVersionForMachOAtPath:(NSString *)path
                                                error:(NSError * _Nullable * _Nullable)error;

/// Returns YES when the Mach-O at `path` has a non-zero FairPlay cryptid.
+ (BOOL)isEncryptedMachOAtPath:(NSString *)path;

/// Compare dotted version strings.  Returns NSOrderedDescending when a > b.
+ (NSComparisonResult)compareVersion:(NSString *)a toVersion:(NSString *)b;

@end

NS_ASSUME_NONNULL_END
