#import "DemoAnalytics.h"
#include <stdlib.h>

static NSString *const kEndpoint = @"https://snapbeauty.cn/u/api/send";
static NSString *const kWebsiteId = @"5e7082a6-7119-4919-8d16-dcdba90da963";
static NSString *const kHostname = @"www.snapbeauty.cn";
static NSString *const kPlatform = @"macos";
static NSString *const kVirtualUrl = @"/demo-app/macos";
static NSString *const kAppVersion = @"1.4.8";
static NSString *const kUtmCampaign = @"demo_v148";
static NSString *const kEnabledKey = @"snapbeauty_demo_analytics_enabled";
static const double kPerfWindowSec = 5.0;

@implementation DemoAnalytics {
    dispatch_queue_t _queue;
    NSURLSession *_session;
    NSLock *_lock;
    NSLock *_perfLock;
    BOOL _releaseBuild;
    BOOL _forceUpload;
    BOOL _userEnabled;
    BOOL _launchReported;
    BOOL _cameraReported;
    BOOL _depthReported;
    NSMutableSet<NSString *> *_triedModules;
    NSTimeInterval _sessionStart;
    NSString *_osMajor;
    NSString *_screenDim;

    NSInteger _perfReportsSent;
    BOOL _perfHeavyTriggered;
    NSTimeInterval _perfWindowStart;
    NSInteger _perfFrameCount;
    double _perfFrameMsSum;
}

+ (instancetype)shared {
    static DemoAnalytics *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[DemoAnalytics alloc] init];
    });
    return instance;
}

+ (NSString *)privacyNotice {
    return @"本体验包仅上报匿名功能体验与帧率分桶统计（不含设备唯一标识与画面数据），正式交付的 SDK 不含任何统计上报";
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
#ifdef DEBUG
    _releaseBuild = NO;
#else
    _releaseBuild = YES;
#endif
    const char *forceEnv = getenv("SNAPBEAUTY_ANALYTICS_FORCE_SEND");
    _forceUpload = (forceEnv && forceEnv[0] == '1');

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    _userEnabled = [defaults objectForKey:kEnabledKey] == nil ? YES : [defaults boolForKey:kEnabledKey];

    _queue = dispatch_queue_create("ai.snapbeauty.demo.analytics", DISPATCH_QUEUE_SERIAL);
    _lock = [[NSLock alloc] init];
    _perfLock = [[NSLock alloc] init];
    _triedModules = [NSMutableSet set];
    _sessionStart = [NSProcessInfo processInfo].systemUptime;

    NSOperatingSystemVersion ver = [NSProcessInfo processInfo].operatingSystemVersion;
    _osMajor = [NSString stringWithFormat:@"%ld", (long)ver.majorVersion];

    NSScreen *mainScreen = [NSScreen mainScreen];
    if (mainScreen) {
        CGFloat scale = mainScreen.backingScaleFactor ?: 1.0;
        NSInteger w = (NSInteger)llround(mainScreen.frame.size.width * scale);
        NSInteger h = (NSInteger)llround(mainScreen.frame.size.height * scale);
        _screenDim = [NSString stringWithFormat:@"%ldx%ld", (long)w, (long)h];
    } else {
        _screenDim = @"0x0";
    }

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 3.0;
    config.timeoutIntervalForResource = 3.0;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    _session = [NSURLSession sessionWithConfiguration:config];
    return self;
}

- (BOOL)isEnabled {
    [_lock lock];
    BOOL v = _userEnabled;
    [_lock unlock];
    return v;
}

- (void)setEnabled:(BOOL)enabled {
    [_lock lock];
    _userEnabled = enabled;
    [_lock unlock];
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kEnabledKey];
}

- (NSString *)currentLang {
    NSString *preferred = [NSLocale preferredLanguages].firstObject ?: [NSLocale currentLocale].localeIdentifier;
    return [preferred stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
}

- (NSString *)resolutionBucketWidth:(NSInteger)width height:(NSInteger)height {
    if (width <= 0 || height <= 0) return @"other";
    NSInteger s = MIN(width, height);
    NSInteger l = MAX(width, height);
    if (s >= 680 && s <= 760 && l >= 1200 && l <= 1360) return @"720p";
    if (s >= 1020 && s <= 1120 && l >= 1880 && l <= 2000) return @"1080p";
    return @"other";
}

- (NSString *)fpsBucket:(double)fps {
    if (fps < 20.0) return @"<20";
    if (fps < 28.0) return @"20-28";
    return @"28-30+";
}

- (NSString *)frameMsBucket:(double)ms {
    if (ms < 20.0) return @"<20ms";
    if (ms < 30.0) return @"20-30ms";
    if (ms < 45.0) return @"30-45ms";
    return @">45ms";
}

- (NSString *)stayBucket:(NSInteger)seconds {
    if (seconds < 15) return @"<15s";
    if (seconds < 60) return @"15-60s";
    if (seconds < 180) return @"1-3m";
    return @">3m";
}

- (void)trackAppLaunch {
    [_lock lock];
    BOOL shouldSend = !_launchReported;
    _launchReported = YES;
    [_lock unlock];
    if (!shouldSend) return;
    [self sendEvent:@"demo_app_launch" data:@{
        @"platform": kPlatform,
        @"app_version": kAppVersion,
        @"os_major": _osMajor,
        @"lang": [self currentLang]
    }];
}

- (void)trackCameraReadyWithStatus:(NSString *)status
                         errorCode:(NSString *)errorCode
                             width:(NSInteger)width
                            height:(NSInteger)height {
    [_lock lock];
    BOOL shouldSend = !_cameraReported;
    _cameraReported = YES;
    [_lock unlock];
    if (!shouldSend) return;
    [self sendEvent:@"demo_camera_ready" data:@{
        @"platform": kPlatform,
        @"status": status ?: @"init_error",
        @"error_code": errorCode.length > 0 ? errorCode : @"none",
        @"resolution": [self resolutionBucketWidth:width height:height]
    }];
}

- (void)trackFeatureTryModule:(NSString *)module preset:(NSString *)preset {
    NSString *clean = [module stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length == 0) return;
    [_lock lock];
    BOOL firstTime = ![_triedModules containsObject:clean];
    if (firstTime) [_triedModules addObject:clean];
    [_lock unlock];
    if (!firstTime) return;

    if ([clean isEqualToString:@"avatar_3d"] || [clean isEqualToString:@"segmentation"] ||
        [clean isEqualToString:@"sticker"] || [clean isEqualToString:@"gesture"] ||
        [clean isEqualToString:@"multi_face"]) {
        [_perfLock lock];
        if (!_perfHeavyTriggered && _perfReportsSent == 1) {
            _perfHeavyTriggered = YES;
            _perfWindowStart = 0;
            _perfFrameCount = 0;
            _perfFrameMsSum = 0;
        }
        [_perfLock unlock];
    }

    [self sendEvent:@"demo_feature_try" data:@{
        @"platform": kPlatform,
        @"module": clean,
        @"preset": preset.length > 0 ? preset : @"default"
    }];
}

- (void)recordFrameSampleMs:(double)processMs activeModules:(NSInteger)activeModules {
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    NSDictionary *payloadData = nil;
    [_perfLock lock];
    if (_perfReportsSent < 2 && (_perfReportsSent == 0 || _perfHeavyTriggered)) {
        if (_perfWindowStart == 0) {
            _perfWindowStart = now;
            _perfFrameCount = 1;
            _perfFrameMsSum = processMs > 0 ? processMs : 0;
        } else {
            _perfFrameCount += 1;
            _perfFrameMsSum += (processMs > 0 ? processMs : 0);
            double elapsed = now - _perfWindowStart;
            if (elapsed >= kPerfWindowSec && _perfFrameCount >= 10) {
                double fps = (double)_perfFrameCount / (elapsed > 0.001 ? elapsed : 0.001);
                double avgMs = _perfFrameMsSum / (double)_perfFrameCount;
                _perfReportsSent += 1;
                _perfWindowStart = 0;
                _perfFrameCount = 0;
                _perfFrameMsSum = 0;
                payloadData = @{
                    @"platform": kPlatform,
                    @"fps_bucket": [self fpsBucket:fps],
                    @"frame_ms_bucket": [self frameMsBucket:avgMs],
                    @"active_modules_count": @(MAX(0, activeModules))
                };
            }
        }
    }
    [_perfLock unlock];
    if (payloadData) {
        [self sendEvent:@"demo_perf_bucket" data:payloadData];
    }
}

- (void)trackSessionDepth {
    [_lock lock];
    BOOL shouldSend = !_depthReported;
    _depthReported = YES;
    NSUInteger count = _triedModules.count;
    [_lock unlock];
    if (!shouldSend) return;
    NSInteger staySec = MAX(0, (NSInteger)([NSProcessInfo processInfo].systemUptime - _sessionStart));
    [self sendEvent:@"demo_session_depth" data:@{
        @"platform": kPlatform,
        @"modules_tried_count": @(count),
        @"stay_bucket": [self stayBucket:staySec]
    }];
}

- (void)trackCtaClick:(NSString *)target {
    [self sendEvent:@"demo_cta_click" data:@{
        @"platform": kPlatform,
        @"target": target ?: @"trial"
    }];
}

- (NSURL *)ctaURLForTarget:(NSString *)target {
    NSString *utm = [NSString stringWithFormat:@"utm_source=demo_app&utm_medium=%@&utm_campaign=%@", kPlatform, kUtmCampaign];
    NSString *urlStr;
    if ([target isEqualToString:@"trial"]) {
        urlStr = [NSString stringWithFormat:@"https://www.snapbeauty.cn/trial.html?%@", utm];
    } else if ([target isEqualToString:@"api_docs"]) {
        urlStr = [NSString stringWithFormat:@"https://www.snapbeauty.cn/api.html?%@", utm];
    } else if ([target isEqualToString:@"pricing"]) {
        urlStr = [NSString stringWithFormat:@"https://www.snapbeauty.cn/?%@#pricing", utm];
    } else {
        urlStr = [NSString stringWithFormat:@"https://www.snapbeauty.cn/?contact=trial&%@", utm];
    }
    return [NSURL URLWithString:urlStr];
}

- (void)openCTA:(NSString *)target {
    [self trackCtaClick:target];
    NSURL *url = [self ctaURLForTarget:target];
    if (url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSWorkspace sharedWorkspace] openURL:url];
        });
    }
}

- (void)showAboutModalForWindow:(nullable NSWindow *)parentWindow {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"SnapBeauty 官方体验包 · SDK %@", kAppVersion];
    alert.informativeText = [DemoAnalytics privacyNotice];
    [alert addButtonWithTitle:@"关闭"];
    [alert addButtonWithTitle:@"15 天全功能试用 ↗"];
    [alert addButtonWithTitle:@"五端接入文档 ↗"];
    [alert addButtonWithTitle:@"在线咨询 ↗"];

    NSButton *checkbox = [NSButton checkboxWithTitle:@"允许匿名功能与帧率统计" target:nil action:nil];
    checkbox.state = [self isEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    alert.accessoryView = checkbox;

    void (^handleResponse)(NSModalResponse) = ^(NSModalResponse resp) {
        [self setEnabled:(checkbox.state == NSControlStateValueOn)];
        if (resp == NSAlertSecondButtonReturn) {
            [self openCTA:@"trial"];
        } else if (resp == NSAlertThirdButtonReturn) {
            [self openCTA:@"api_docs"];
        } else if (resp == NSAlertThirdButtonReturn + 1) {
            [self openCTA:@"chat"];
        }
    };

    if (parentWindow) {
        [alert beginSheetModalForWindow:parentWindow completionHandler:handleResponse];
    } else {
        handleResponse([alert runModal]);
    }
}

- (void)sendEvent:(NSString *)name data:(NSDictionary *)data {
    [_lock lock];
    BOOL enabled = _userEnabled;
    BOOL allowNetwork = _releaseBuild || _forceUpload;
    [_lock unlock];
    if (!enabled) return;

    NSDictionary *bodyObj = @{
        @"type": @"event",
        @"payload": @{
            @"website": kWebsiteId,
            @"hostname": kHostname,
            @"url": kVirtualUrl,
            @"language": [self currentLang],
            @"screen": _screenDim,
            @"name": name,
            @"data": data
        }
    };

    dispatch_async(_queue, ^{
        NSData *json = [NSJSONSerialization dataWithJSONObject:bodyObj options:0 error:nil];
        if (!json) return;
        if (!allowNetwork) {
            NSString *str = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
            NSLog(@"[DemoAnalytics][dry-run] %@ %@", name, str);
            return;
        }
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kEndpoint]];
        req.HTTPMethod = @"POST";
        req.timeoutInterval = 3.0;
        [req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
        [req setValue:kWebsiteId forHTTPHeaderField:@"x-umami-website-id"];
        [req setValue:kHostname forHTTPHeaderField:@"x-umami-hostname"];
        NSString *ua = [NSString stringWithFormat:@"Mozilla/5.0 (Macintosh; Intel Mac OS X %@_0) AppleWebKit/605.1.15 SnapBeautyDemo/%@",
                        self->_osMajor, kAppVersion];
        [req setValue:ua forHTTPHeaderField:@"User-Agent"];
        req.HTTPBody = json;
        NSURLSessionDataTask *task = [self->_session dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            (void)d; (void)r; (void)e;
        }];
        [task resume];
    });
}

@end
