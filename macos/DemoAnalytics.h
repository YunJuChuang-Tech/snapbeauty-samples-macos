#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Lightweight, zero-third-party-SDK, privacy-compliant Umami telemetry strictly for the official
/// SnapBeauty macOS Demo / Sample App shell. Never ship inside libSnapBeauty.dylib.
@interface DemoAnalytics : NSObject

+ (instancetype)shared;
+ (NSString *)privacyNotice;

@property (nonatomic, assign, getter=isEnabled) BOOL enabled;

- (void)trackAppLaunch;
- (void)trackCameraReadyWithStatus:(NSString *)status
                         errorCode:(NSString *)errorCode
                             width:(NSInteger)width
                            height:(NSInteger)height;
- (void)trackFeatureTryModule:(NSString *)module preset:(NSString *)preset;
- (void)recordFrameSampleMs:(double)processMs activeModules:(NSInteger)activeModules;
- (void)trackSessionDepth;
- (void)trackCtaClick:(NSString *)target;
- (NSURL *)ctaURLForTarget:(NSString *)target;
- (void)openCTA:(NSString *)target;
- (void)showAboutModalForWindow:(nullable NSWindow *)parentWindow;

@end

NS_ASSUME_NONNULL_END
