#import "Clock.h"
#import <dlfcn.h>
#import <membership.h>
#import <unistd.h>
#import <uuid/uuid.h>

// Only the system date/time views are loaded, without activating loginwindow.
@protocol ClockSource
+ (id)sharedClockSettingsManager;
- (id)clockSettingsForUserWithGUID:(NSString *)guid;
- (BOOL)showsBigClock;
- (void)setClockSettings:(id)settings;
- (void)_updateTime;
@end

NSArray<NSViewController *> *BDClockControllers(void) {
    static void *library;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        library = dlopen("/System/Library/PrivateFrameworks/LoginUIKit.framework/LoginUIKit", RTLD_LAZY | RTLD_LOCAL);
    });
    if (!library) return nil;
    @try {
        uuid_t user;
        if (mbr_uid_to_uuid(getuid(), user) != 0) return nil;
        uuid_string_t guid;
        uuid_unparse_upper(user, guid);
        Class<ClockSource> provider = (Class<ClockSource>)NSClassFromString(@"LUIClockSettingsManager");
        id<ClockSource> manager = [provider sharedClockSettingsManager];
        id<ClockSource> settings = [manager clockSettingsForUserWithGUID:[NSString stringWithUTF8String:guid]];
        if (!settings) return nil;
        if (![settings showsBigClock]) return @[];
        NSMutableArray *views = [NSMutableArray array];
        for (NSString *type in @[@"LUI2DateViewController", @"LUI2BigTimeViewController"]) {
            NSViewController<ClockSource> *controller = [[NSClassFromString(type) alloc] init];
            if (![controller isKindOfClass:NSViewController.class]) return nil;
            [controller setClockSettings:settings];
            if (!controller.view) return nil;
            [views addObject:controller];
        }
        return views;
    } @catch (NSException *exception) {
        return nil;
    }
}

void BDTickClock(NSViewController *clock) {
    @try {
        if ([clock respondsToSelector:@selector(_updateTime)]) [(id<ClockSource>)clock _updateTime];
    } @catch (NSException *exception) {}
}
