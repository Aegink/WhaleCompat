// WhaleCore public ObjC interface.  This file is the only Swift-visible API
// surface for CoreKit; implementation is a thin JSON bridge in WhaleCore.mm.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WCProgressEvent : NSObject
@property (nonatomic, copy) NSString *type;       // stage|log|progress|error|done
@property (nonatomic, copy) NSString *stage;
@property (nonatomic) NSInteger percent;
@property (nonatomic, copy) NSString *message;
@property (nonatomic) NSInteger code;
@end

typedef void (^WCProgressHandler)(WCProgressEvent *event);

@interface WhaleCore : NSObject

+ (NSDictionary *)probeIPA:(NSString *)ipaPath;
+ (NSDictionary *)probeBinary:(NSString *)path;
+ (NSDictionary *)inspectPlugin:(NSString *)pluginPath;

+ (NSDictionary *)extractDebPlugin:(NSString *)debPath toDirectory:(NSString *)outDir;
+ (NSDictionary *)importPluginPackage:(NSString *)zipPath toDirectory:(NSString *)outDir;

+ (BOOL)runConversionWithInput:(NSString *)inputIPA
                      workDir:(NSString *)workDir
                    outputIPA:(NSString *)outputIPA
                     planJSON:(NSString *)planJSON
                     progress:(nullable WCProgressHandler)progress
                       result:(NSDictionary * _Nullable * _Nullable)result;

+ (void)cancelCurrentConversion;
+ (NSDictionary *)validateIPA:(NSString *)ipaPath;
+ (NSString *)sha256OfFile:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
