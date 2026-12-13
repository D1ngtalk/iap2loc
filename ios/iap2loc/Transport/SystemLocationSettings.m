#import "SystemLocationSettings.h"
#import <string.h>

NSNumber *IAP2ReadAirplaneMode(NSString **error) {
    static id preferences;
    static NSString *loadError;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            NSBundle *bundle = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AppSupport.framework"];
            if (![bundle load]) { loadError = @"AppSupport unavailable"; return; }
            Class cls = NSClassFromString(@"RadiosPreferences");
            if (!cls) { loadError = @"RadiosPreferences unavailable"; return; }
            preferences = [[cls alloc] init];
        } @catch (NSException *exception) { loadError = exception.reason; }
    });
    if (!preferences) { if (error) *error = loadError; return nil; }
    @synchronized (preferences) {
        @try {
            SEL refresh = NSSelectorFromString(@"refresh");
            NSMethodSignature *refreshSignature = [preferences methodSignatureForSelector:refresh];
            if (refreshSignature && refreshSignature.numberOfArguments == 2 &&
                strcmp(refreshSignature.methodReturnType, @encode(void)) == 0) {
                NSInvocation *call = [NSInvocation invocationWithMethodSignature:refreshSignature];
                call.target = preferences; call.selector = refresh; [call invoke];
            }
            SEL selector = NSSelectorFromString(@"airplaneMode");
            NSMethodSignature *signature = [preferences methodSignatureForSelector:selector];
            const char *type = signature.methodReturnType;
            if (!signature || signature.numberOfArguments != 2 || signature.methodReturnLength != sizeof(BOOL) ||
                (strcmp(type, @encode(BOOL)) != 0 && strcmp(type, "B") != 0 && strcmp(type, "c") != 0)) {
                if (error) *error = @"airplaneMode signature unavailable";
                return nil;
            }
            NSInvocation *call = [NSInvocation invocationWithMethodSignature:signature];
            call.target = preferences; call.selector = selector; [call invoke];
            BOOL enabled = NO; [call getReturnValue:&enabled];
            return @(enabled);
        } @catch (NSException *exception) {
            if (error) *error = exception.reason;
            return nil;
        }
    }
}
