#import <objc/runtime.h>

@interface Foo
- (void)setHoverStyle:(id)style;
+ (id)operatingSystemVersion;
@end

@implementation Foo
- (void)setHoverStyle:(id)style {
    (void)style;
}

+ (id)operatingSystemVersion {
    return nil;
}
@end
