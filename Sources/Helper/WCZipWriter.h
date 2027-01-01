//
//  WCZipWriter.h
//  WhaleCompat
//
//  Zero-dependency store-only ZIP writer used for local installed-app
//  extraction.  The archive is intentionally uncompressed and preserves
//  Unix permissions and symlink entries.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WCZipWriter : NSObject

/// Recursively archives the contents of `sourceRoot`.  The source root's last
/// path component is retained as the first archive directory entry.
+ (BOOL)writeStoreZipFromDirectory:(NSString *)sourceRoot
                        outputPath:(NSString *)outputPath
                             error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
