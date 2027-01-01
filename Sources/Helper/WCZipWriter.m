//
//  WCZipWriter.m
//  WhaleCompat
//

#import "WCZipWriter.h"

@interface WCZipEntry : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) uint32_t crc;
@property (nonatomic, assign) uint64_t size;
@property (nonatomic, assign) uint32_t offset;
@property (nonatomic, assign) uint16_t modTime;
@property (nonatomic, assign) uint16_t modDate;
@property (nonatomic, assign) uint32_t externalAttributes;
@end

@implementation WCZipEntry
@end

static uint32_t WCCRC32(const void *bytes, NSUInteger length, uint32_t initial) {
    static uint32_t table[256];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (uint32_t bit = 0; bit < 8; bit++) {
                c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            }
            table[i] = c;
        }
    });

    uint32_t crc = initial ^ 0xFFFFFFFFu;
    const uint8_t *p = bytes;
    for (NSUInteger i = 0; i < length; i++) {
        crc = table[(crc ^ p[i]) & 0xFF] ^ (crc >> 8);
    }
    return crc ^ 0xFFFFFFFFu;
}

static void WCDOSDateTime(NSDate *date, uint16_t *outTime, uint16_t *outDate) {
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *c = [calendar components:NSCalendarUnitYear | NSCalendarUnitMonth |
                                               NSCalendarUnitDay | NSCalendarUnitHour |
                                               NSCalendarUnitMinute | NSCalendarUnitSecond
                                     fromDate:date ?: NSDate.date];
    NSInteger year = MAX(1980, c.year);
    *outTime = (uint16_t)(((c.hour & 31) << 11) |
                          ((c.minute & 63) << 5) |
                          ((c.second / 2) & 31));
    *outDate = (uint16_t)((((year - 1980) & 127) << 9) |
                          ((c.month & 15) << 5) |
                          (c.day & 31));
}

static BOOL WCWriteBytes(NSFileHandle *handle, const void *bytes, NSUInteger length,
                         NSError **error) {
    if (length == 0) return YES;
    return [handle writeData:[NSData dataWithBytes:bytes length:length] error:error];
}

static BOOL WCWriteUInt16(NSFileHandle *handle, uint16_t value, NSError **error) {
    uint8_t b[2] = {value & 0xFF, (value >> 8) & 0xFF};
    return WCWriteBytes(handle, b, sizeof(b), error);
}

static BOOL WCWriteUInt32(NSFileHandle *handle, uint32_t value, NSError **error) {
    uint8_t b[4] = {value & 0xFF, (value >> 8) & 0xFF,
                    (value >> 16) & 0xFF, (value >> 24) & 0xFF};
    return WCWriteBytes(handle, b, sizeof(b), error);
}

static BOOL WCCalculateFileCRC(NSURL *fileURL, uint32_t *outCRC, uint64_t *outSize,
                                NSError **error) {
    NSFileHandle *input = [NSFileHandle fileHandleForReadingFromURL:fileURL error:error];
    if (!input) return NO;

    uint32_t crc = 0;
    uint64_t size = 0;
    while (YES) {
        @autoreleasepool {
            NSData *chunk = [input readDataOfLength:1024 * 1024];
            if (chunk.length == 0) break;
            crc = WCCRC32(chunk.bytes, chunk.length, crc);
            size += chunk.length;
        }
    }
    [input closeFile];
    *outCRC = crc;
    *outSize = size;
    return YES;
}

static BOOL WCWriteFileData(NSURL *fileURL, NSFileHandle *output, NSError **error) {
    NSFileHandle *input = [NSFileHandle fileHandleForReadingFromURL:fileURL error:error];
    if (!input) return NO;

    BOOL ok = YES;
    while (ok) {
        @autoreleasepool {
            NSData *chunk = [input readDataOfLength:1024 * 1024];
            if (chunk.length == 0) break;
            ok = [output writeData:chunk error:error];
        }
    }
    [input closeFile];
    return ok;
}

static BOOL WCWriteLocalHeader(NSFileHandle *output, WCZipEntry *entry,
                               NSData *nameData, NSError **error) {
    return WCWriteUInt32(output, 0x04034b50, error) &&
           WCWriteUInt16(output, 20, error) &&
           WCWriteUInt16(output, 0x0800, error) &&
           WCWriteUInt16(output, 0, error) &&
           WCWriteUInt16(output, entry.modTime, error) &&
           WCWriteUInt16(output, entry.modDate, error) &&
           WCWriteUInt32(output, entry.crc, error) &&
           WCWriteUInt32(output, (uint32_t)entry.size, error) &&
           WCWriteUInt32(output, (uint32_t)entry.size, error) &&
           WCWriteUInt16(output, (uint16_t)nameData.length, error) &&
           WCWriteUInt16(output, 0, error) &&
           WCWriteBytes(output, nameData.bytes, nameData.length, error);
}

static BOOL WCWriteCentralDirectory(NSFileHandle *output, NSArray<WCZipEntry *> *entries,
                                     NSUInteger *outSize, NSUInteger *outOffset,
                                     NSError **error) {
    *outOffset = (NSUInteger)output.offsetInFile;
    NSUInteger size = 0;

    for (WCZipEntry *entry in entries) {
        NSData *nameData = [entry.name dataUsingEncoding:NSUTF8StringEncoding];
        if (!nameData) return NO;
        NSUInteger before = (NSUInteger)output.offsetInFile;

        BOOL ok = WCWriteUInt32(output, 0x02014b50, error) &&
                  WCWriteUInt16(output, 20, error) &&
                  WCWriteUInt16(output, 20, error) &&
                  WCWriteUInt16(output, 0x0800, error) &&
                  WCWriteUInt16(output, 0, error) &&
                  WCWriteUInt16(output, entry.modTime, error) &&
                  WCWriteUInt16(output, entry.modDate, error) &&
                  WCWriteUInt32(output, entry.crc, error) &&
                  WCWriteUInt32(output, (uint32_t)entry.size, error) &&
                  WCWriteUInt32(output, (uint32_t)entry.size, error) &&
                  WCWriteUInt16(output, (uint16_t)nameData.length, error) &&
                  WCWriteUInt16(output, 0, error) &&
                  WCWriteUInt16(output, 0, error) &&
                  WCWriteUInt16(output, 0, error) &&
                  WCWriteUInt16(output, 0, error) &&
                  WCWriteUInt32(output, entry.externalAttributes, error) &&
                  WCWriteUInt32(output, (uint32_t)entry.offset, error) &&
                  WCWriteBytes(output, nameData.bytes, nameData.length, error);
        if (!ok) return NO;
        size += (NSUInteger)output.offsetInFile - before;
    }

    *outSize = size;
    return YES;
}

static BOOL WCWriteEndOfCentralDirectory(NSFileHandle *output, NSUInteger count,
                                          NSUInteger centralSize, NSUInteger centralOffset,
                                          NSError **error) {
    return WCWriteUInt32(output, 0x06054b50, error) &&
           WCWriteUInt16(output, 0, error) &&
           WCWriteUInt16(output, 0, error) &&
           WCWriteUInt16(output, (uint16_t)count, error) &&
           WCWriteUInt16(output, (uint16_t)count, error) &&
           WCWriteUInt32(output, (uint32_t)centralSize, error) &&
           WCWriteUInt32(output, (uint32_t)centralOffset, error) &&
           WCWriteUInt16(output, 0, error);
}

@implementation WCZipWriter

+ (BOOL)writeStoreZipFromDirectory:(NSString *)sourceRoot
                        outputPath:(NSString *)outputPath
                             error:(NSError * _Nullable * _Nullable)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *outputParent = outputPath.stringByDeletingLastPathComponent;
    if (![fm createDirectoryAtPath:outputParent withIntermediateDirectories:YES
                       attributes:nil error:error]) {
        return NO;
    }

    NSString *tempPath = [outputPath stringByAppendingFormat:@".tmp.%d", getpid()];
    [fm removeItemAtPath:tempPath error:nil];
    [fm createFileAtPath:tempPath contents:nil attributes:nil];

    NSFileHandle *output = [NSFileHandle fileHandleForWritingAtPath:tempPath];
    if (!output) {
        if (error) {
            *error = [NSError errorWithDomain:@"WCZipWriter" code:1
                                     userInfo:@{NSLocalizedDescriptionKey:@"cannot create zip file"}];
        }
        return NO;
    }

    NSMutableArray<WCZipEntry *> *entries = [NSMutableArray array];
    BOOL success = NO;

    @try {
        NSURL *rootURL = [NSURL fileURLWithPath:sourceRoot isDirectory:YES];
        NSDirectoryEnumerator *enumerator = [fm enumeratorAtURL:rootURL
                                    includingPropertiesForKeys:@[NSURLIsDirectoryKey,
                                                                 NSURLIsSymbolicLinkKey,
                                                                 NSURLContentModificationDateKey]
                                                       options:0
                                                  errorHandler:^BOOL(NSURL *url, NSError *err) {
                                                      return YES;
                                                  }];

        // The enumerator includes `Payload/` itself because sourceRoot is the
        // temporary package root containing Payload/.  Do not add a second
        // temporary-UUID directory entry; standard IPAs use Payload/<App>.app.
        for (NSURL *fileURL in enumerator) {
            NSString *absolutePath = fileURL.path;
            if (![absolutePath hasPrefix:sourceRoot]) continue;

            NSString *relativeName = [absolutePath substringFromIndex:sourceRoot.length + 1];
            if (relativeName.length == 0) continue;

            NSNumber *isDirectory = nil;
            NSNumber *isSymlink = nil;
            [fileURL getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
            [fileURL getResourceValue:&isSymlink forKey:NSURLIsSymbolicLinkKey error:nil];

            BOOL directory = isDirectory.boolValue;
            BOOL symlink = isSymlink.boolValue;
            if (directory && ![relativeName hasSuffix:@"/"]) {
                relativeName = [relativeName stringByAppendingString:@"/"];
            }

            NSDictionary *attributes = [fm attributesOfItemAtPath:absolutePath error:nil];
            WCZipEntry *entry = [[WCZipEntry alloc] init];
            entry.name = relativeName;
            uint16_t wcModTime = 0, wcModDate = 0;
            WCDOSDateTime(attributes[NSFileModificationDate], &wcModTime, &wcModDate);
            entry.modTime = wcModTime;
            entry.modDate = wcModDate;

            if (directory) {
                entry.externalAttributes = (040755u << 16);
            } else if (symlink) {
                entry.externalAttributes = (0120777u << 16);
            } else {
                NSNumber *permissions = attributes[NSFilePosixPermissions];
                uint32_t mode = permissions ? (permissions.unsignedIntValue & 0777) : 0644;
                entry.externalAttributes = ((0100000u | mode) << 16);
            }

            if (symlink) {
                NSString *target = [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:absolutePath error:error];
                if (!target) {
                    @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"read symlink" userInfo:nil];
                }
                NSData *targetData = [target dataUsingEncoding:NSUTF8StringEncoding];
                entry.crc = WCCRC32(targetData.bytes, targetData.length, 0);
                entry.size = targetData.length;
            } else if (!directory) {
                uint32_t wcCRC = 0;
                uint64_t wcSize = 0;
                if (!WCCalculateFileCRC(fileURL, &wcCRC, &wcSize, error)) {
                    @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"calculate crc" userInfo:nil];
                }
                entry.crc = wcCRC;
                entry.size = wcSize;
            }

            entry.offset = (uint32_t)output.offsetInFile;
            NSData *nameData = [entry.name dataUsingEncoding:NSUTF8StringEncoding];
            if (!nameData || !WCWriteLocalHeader(output, entry, nameData, error)) {
                @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"local header" userInfo:nil];
            }

            if (symlink) {
                NSString *target = [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:absolutePath error:error];
                NSData *targetData = [target dataUsingEncoding:NSUTF8StringEncoding];
                if (!WCWriteBytes(output, targetData.bytes, targetData.length, error)) {
                    @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"symlink data" userInfo:nil];
                }
            } else if (!directory) {
                if (!WCWriteFileData(fileURL, output, error)) {
                    @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"file data" userInfo:nil];
                }
            }

            [entries addObject:entry];
        }

        NSUInteger centralOffset = 0;
        NSUInteger centralSize = 0;
        if (!WCWriteCentralDirectory(output, entries, &centralSize, &centralOffset, error) ||
            !WCWriteEndOfCentralDirectory(output, entries.count, centralSize, centralOffset, error)) {
            @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"central directory" userInfo:nil];
        }

        [output synchronizeFile];
        [output closeFile];
        output = nil;

        if ([fm fileExistsAtPath:outputPath]) {
            [fm removeItemAtPath:outputPath error:nil];
        }
        if (![fm moveItemAtPath:tempPath toPath:outputPath error:error]) {
            @throw [NSException exceptionWithName:@"WCZipWriter" reason:@"atomic rename" userInfo:nil];
        }
        success = YES;
    } @catch (NSException *exception) {
        if (error && !*error) {
            *error = [NSError errorWithDomain:@"WCZipWriter" code:2
                                     userInfo:@{NSLocalizedDescriptionKey: exception.reason ?: @"zip failed"}];
        }
    } @finally {
        if (output) [output closeFile];
        if (!success) [fm removeItemAtPath:tempPath error:nil];
    }

    return success;
}

@end
