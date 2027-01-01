//
//  WCInstallHelperExtra.h
//  WhaleCompat
//
//  Extension commands implemented by the WhaleCompat wrapper around the
//  official TrollStore RootHelper entry point.  This header is intentionally
//  small; the wrapper's `main` is in WCInstallHelperExtra.m.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Exit code used when an installed app cannot be found by bundle ID.
extern const int WCHelperAppNotFoundExitCode;

/// Exit code used when an app contains a FairPlay-encrypted Mach-O.
/// This intentionally matches TrollStore's main-binary encrypted code (180).
extern const int WCHelperEncryptedExitCode;

NS_ASSUME_NONNULL_END
