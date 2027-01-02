// ObjC++ bridge.  All real logic lives in CoreKit C++ and the C API; this
// file only converts NSDictionary/NSJSONSerialization and forwards progress.
#import "WhaleCore.h"
#import "../CoreKit/wc_core_c.h"
#import "../CoreKit/wc_common.h"
#import "../CoreKit/wc_ipa.h"

#include <string>

using namespace wc;

// WhaleCore.mm calls run_conversion() directly, so the C API's internal
// cancellation flag is not connected to this path.  Keep a bridge-local flag
// and also notify the C API for any future wc_run_plan() caller.
static volatile bool g_whale_mm_cancel = false;

@implementation WCProgressEvent
@end

static id WCNonNull(id value) { return value ?: [NSNull null]; }
static id WCNSFromJson(const Json& j);

static NSDictionary *WCDictFromJson(const Json& j) {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:(NSUInteger)j.obj.size()];
    for (const auto& [key, value] : j.obj) {
        d[[NSString stringWithUTF8String:key.c_str()]] = WCNonNull(WCNSFromJson(value));
    }
    return d;
}

static NSArray *WCArrayFromJson(const Json& j) {
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:(NSUInteger)j.arr.size()];
    for (const auto& v : j.arr) [a addObject:WCNonNull(WCNSFromJson(v))];
    return a;
}

static id WCNSFromJson(const Json& j) {
    switch (j.type) {
        case Json::Null: return [NSNull null];
        case Json::Bool: return @(j.b);
        case Json::Number: return @(j.num);
        case Json::String: return [NSString stringWithUTF8String:j.str.c_str()] ?: @"";
        case Json::Array: return WCArrayFromJson(j);
        case Json::Object: return WCDictFromJson(j);
    }
    return [NSNull null];
}

static Json WCJsonFromNS(id value) {
    if (!value || value == [NSNull null]) return Json();
    if ([value isKindOfClass:[NSString class]]) return Json([(NSString *)value UTF8String]);
    if ([value isKindOfClass:[NSNumber class]]) {
        NSNumber *n = (NSNumber *)value;
        if (CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID()) return Json(n.boolValue);
        return Json(n.doubleValue);
    }
    if ([value isKindOfClass:[NSArray class]]) {
        Json a = Json::array();
        for (id x in (NSArray *)value) a.push(WCJsonFromNS(x));
        return a;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        Json o = Json::object();
        for (id k in (NSDictionary *)value) {
            NSString *ks = [k isKindOfClass:[NSString class]] ? k : [k description];
            o.set([ks UTF8String], WCJsonFromNS(((NSDictionary *)value)[k]));
        }
        return o;
    }
    return Json([[value description] UTF8String]);
}

static NSDictionary *WCRunCString(char *s) {
    if (!s) return @{@"ok": @NO, @"error": @"CoreKit returned no result"};
    string text(s);
    wc_free_string(s);
    NSError *err = nil;
    NSData *data = [NSData dataWithBytes:text.data() length:text.size()];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"JSON parse failed: %@", err.localizedDescription ?: @""]};
    }
    return obj;
}

@implementation WhaleCore

+ (NSDictionary *)probeIPA:(NSString *)ipaPath {
    return WCRunCString(wc_probe_ipa(ipaPath.UTF8String));
}

+ (NSDictionary *)probeBinary:(NSString *)path {
    return WCRunCString(wc_probe_binary(path.UTF8String));
}

+ (NSDictionary *)inspectPlugin:(NSString *)pluginPath {
    return WCRunCString(wc_inspect_plugin(pluginPath.UTF8String));
}

+ (NSDictionary *)extractDebPlugin:(NSString *)debPath toDirectory:(NSString *)outDir {
    return WCRunCString(wc_extract_deb_plugin(debPath.UTF8String, outDir.UTF8String));
}

+ (NSDictionary *)importPluginPackage:(NSString *)zipPath toDirectory:(NSString *)outDir {
    return WCRunCString(wc_import_plugin_package(zipPath.UTF8String, outDir.UTF8String));
}

+ (BOOL)runConversionWithInput:(NSString *)inputIPA
                      workDir:(NSString *)workDir
                    outputIPA:(NSString *)outputIPA
                     planJSON:(NSString *)planJSON
                     progress:(WCProgressHandler)progress
                       result:(NSDictionary * _Nullable * _Nullable)result {
    g_whale_mm_cancel = false;
    __block NSDictionary *out = nil;
    ProgressFn fn;
    if (progress) {
        fn = [progress](const ProgressEvent& e) {
            WCProgressEvent *ev = [[WCProgressEvent alloc] init];
            ev.type = [NSString stringWithUTF8String:e.type.c_str()];
            ev.stage = [NSString stringWithUTF8String:e.stage.c_str()];
            ev.percent = e.percent;
            ev.message = [NSString stringWithUTF8String:e.message.c_str()];
            ev.code = e.code;
            progress(ev);
        };
    }

    Json plan;
    string parseError;
    auto parsed = Json::parse(planJSON.UTF8String ?: "", &parseError);
    if (!parsed) {
        out = @{@"ok": @NO, @"error": [NSString stringWithFormat:@"planJSON 解析失败: %s", parseError.c_str()]};
        if (result) *result = out;
        return NO;
    }
    ConvertOptions opt;
    opt.inputIPA = inputIPA.UTF8String ?: "";
    opt.workDir = workDir.UTF8String ?: "";
    opt.outputIPA = outputIPA.UTF8String ?: "";
    opt.plan = *parsed;
    if (workDir.length > 0) {
        NSURL *workURL = [NSURL fileURLWithPath:workDir isDirectory:YES];
        NSDictionary *vals = [workURL resourceValuesForKeys:@[NSURLVolumeAvailableCapacityForImportantUsageKey] error:nil];
        NSNumber *impCap = vals[NSURLVolumeAvailableCapacityForImportantUsageKey];
        if ([impCap isKindOfClass:[NSNumber class]] && impCap.longLongValue > 0) {
            opt.plan.set("appAvailableDiskBytes", Json((int64_t)impCap.longLongValue));
        }
    }
    opt.progress = fn;
    opt.cancel = &g_whale_mm_cancel;
    Json r = run_conversion(opt);
    out = WCDictFromJson(r);
    if (result) *result = out;
    return r.boolean("ok", false);
}

+ (void)cancelCurrentConversion {
    g_whale_mm_cancel = true;
    wc_cancel_current_conversion();
}

+ (NSDictionary *)validateIPA:(NSString *)ipaPath {
    return WCRunCString(wc_validate_ipa(ipaPath.UTF8String));
}

+ (NSString *)sha256OfFile:(NSString *)path {
    char *s = wc_sha256_file(path.UTF8String);
    if (!s) return @"";
    NSString *r = [NSString stringWithUTF8String:s];
    wc_free_string(s);
    return r;
}

@end
