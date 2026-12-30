#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#include "../examples/sample_license.h"
#import "DemoAnalytics.h"
#include <time.h>

static NSArray<NSDictionary *> *LoadMakeupStyles(NSString *assets) {
    NSString *nested = [assets stringByAppendingPathComponent:@"Assets"];
    if ([NSFileManager.defaultManager fileExistsAtPath:nested]) assets = nested;
    NSString *path = [assets stringByAppendingPathComponent:@"sample_makeup/manifest.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    id manifest = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![manifest isKindOfClass:NSDictionary.class] ||
        ![manifest[@"schema"] isEqual:@1] || ![manifest[@"styles"] isKindOfClass:NSArray.class]) return @[];

    NSMutableArray<NSDictionary *> *styles = [NSMutableArray array];
    for (id style in manifest[@"styles"]) {
        if (![style isKindOfClass:NSDictionary.class] ||
            ![style[@"name"] isKindOfClass:NSString.class] || ![style[@"name"] length] ||
            ![style[@"key"] isKindOfClass:NSString.class] || ![style[@"key"] length] ||
            ![style[@"filter"] isKindOfClass:NSString.class] ||
            ![style[@"files"] isKindOfClass:NSArray.class] || ![style[@"files"] count]) continue;
        BOOL complete = YES;
        for (id file in style[@"files"]) {
            if (![file isKindOfClass:NSString.class] || ![file hasPrefix:@"makeup/"] ||
                [[file pathComponents] containsObject:@".."] ||
                ![NSFileManager.defaultManager isReadableFileAtPath:[assets stringByAppendingPathComponent:file]]) {
                complete = NO;
                break;
            }
        }
        if (complete) [styles addObject:style];
    }
    return styles;
}

// Registers the CC BY-SA host filters shipped with this app (Assets/host-filters/luts/*.png, attribution in
// Assets/host-filters/NOTICE.md). The 8-bit RGB PNGs are read without colour management and passed as opaque RGBA8.
static BOOL RegisterHostFilters(xm_desktop_engine *engine, NSString *assets) {
    NSString *folder = [assets stringByAppendingPathComponent:@"host-filters/luts"];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        if (![name.pathExtension isEqualToString:@"png"]) continue;
        NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
        if (source) CFRelease(source);
        if (!image) return NO;
        const size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
        const size_t bits = CGImageGetBitsPerPixel(image), stride = CGImageGetBytesPerRow(image);
        BOOL ok = CGImageGetBitsPerComponent(image) == 8 && (bits == 24 || bits == 32);
        if (ok) {
            CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
            const uint8_t *pixels = CFDataGetBytePtr(data);
            NSMutableData *rgba = [NSMutableData dataWithLength:width * height * 4];
            uint8_t *out = rgba.mutableBytes;
            for (size_t y = 0; y < height; ++y) for (size_t x = 0; x < width; ++x) {
                const uint8_t *s = pixels + y * stride + x * (bits / 8); uint8_t *d = out + (y * width + x) * 4;
                d[0] = s[0]; d[1] = s[1]; d[2] = s[2]; d[3] = 255;
            }
            CFRelease(data);
            ok = xm_desktop_engine_register_filter(engine, name.stringByDeletingPathExtension.UTF8String, out,
                                                   (int32_t)width, (int32_t)height) == XM_OK;
            if (!ok) NSLog(@"SnapBeauty host filter %@: %s", name, xm_desktop_last_error(engine));
        }
        CGImageRelease(image);
        if (!ok) return NO;
    }
    return YES;
}

static const float lipColors[6][4] = {{0,0,0,0}, {.425f,.135f,.130f,.780f}, {.495f,.088f,.075f,.850f},
    {.455f,.120f,.106f,.820f}, {.515f,.118f,.088f,.840f}, {.415f,.012f,.032f,.900f}};
static const char *const kBlushIds[] = {NULL, "peach", "apricot", "rose", "berry", "sunburn", "tipsy"};
static const char *const kBrowIds[] = {NULL, "natural", "soft", "wild", "arch", "fine", "bold"};
static const char *const kEyePresetIds[] = {"daily", "sweet", "smoky", "glam", "cool", "forest"};
static const char *const kLensIds[] = {"amber_brown", "milk_tea", "mist_gray", "hazel_gold", "ocean_blue", "olive_green"};

static BOOL ApplyParameters(xm_desktop_engine *engine, BOOL malePreset, NSDictionary *style, NSInteger lipstick, float strength) {
    float values[XM_PARAM_COUNT];
    xm_params_neutral(values); // Neutral start: zero-filling would push the twelve bidirectional face controls (neutral 0.5) to one extreme.
    if (malePreset) {
        values[XM_PARAM_SMOOTHING] = 3.9f;
        values[XM_PARAM_BRIGHTENING] = 0.35f;
        values[XM_PARAM_ROSINESS] = 0.12f;
        values[XM_PARAM_SHAPE_FACE_SLIMMING] = 0.24f;
        values[XM_PARAM_SHAPE_FACE_V_TAPER] = 0.16f;
        values[XM_PARAM_SHAPE_FACE_SHRINKING] = 0.15f;
        values[XM_PARAM_SHAPE_CHIN_LENGTH] = 0.50f;
        values[XM_PARAM_SHAPE_EYE_SCALE] = 0.18f;
        values[XM_PARAM_SHAPE_NOSE_WIDTH] = 0.14f;
        values[XM_PARAM_SKIN_SHARPNESS] = 0.22f;
        values[XM_PARAM_SKIN_TEXTURE] = 0.06f;
        values[XM_PARAM_SKIN_BLEMISH_REMOVAL] = 0.48f;
        values[XM_PARAM_SKIN_EYE_BRIGHTENING] = 0.28f;
        values[XM_PARAM_SKIN_UNDEREYE_BAGS] = 0.55f;
        values[XM_PARAM_SKIN_SMILE_LINES] = 0.35f;
        values[XM_PARAM_SKIN_FACE_CONTOUR] = 0.18f;
#if XM_PARAM_COUNT >= 46
        values[XM_PARAM_SKIN_AEGYO_SAL] = 0.40f;
#endif
    } else {
        values[XM_PARAM_SMOOTHING] = 3.9f;
        values[XM_PARAM_BRIGHTENING] = 0.35f;
        values[XM_PARAM_ROSINESS] = 0.10f;
        values[XM_PARAM_SHAPE_FACE_SLIMMING] = 0.28f;
        values[XM_PARAM_SHAPE_FACE_V_TAPER] = 0.22f;
        values[XM_PARAM_SHAPE_FACE_SHRINKING] = 0.15f;
        values[XM_PARAM_SHAPE_CHEEKBONE_WIDTH] = 0.15f;
        values[XM_PARAM_SHAPE_JAW_WIDTH] = 0.18f;
        values[XM_PARAM_SHAPE_EYE_SCALE] = 0.18f;
        values[XM_PARAM_SHAPE_EYE_ROUNDNESS] = 0.10f;
        values[XM_PARAM_SHAPE_NOSE_WIDTH] = 0.14f;
        values[XM_PARAM_SKIN_SHARPNESS] = 0.40f;
        values[XM_PARAM_SKIN_TEXTURE] = 0.12f;
        values[XM_PARAM_SKIN_BLEMISH_REMOVAL] = 0.38f;
        values[XM_PARAM_SKIN_EYE_BRIGHTENING] = 0.28f;
        values[XM_PARAM_SKIN_UNDEREYE_BAGS] = 0.45f;
        values[XM_PARAM_SKIN_SMILE_LINES] = 0.35f;
        values[XM_PARAM_SKIN_FACE_CONTOUR] = 0.28f;
#if XM_PARAM_COUNT >= 46
        values[XM_PARAM_SKIN_AEGYO_SAL] = 0.90f;
#endif
    }
    float intensity = style ? 0.6f : 0.0f;
    values[XM_PARAM_MAKEUP_INTENSITY] = intensity;
    values[XM_PARAM_FILTER_INTENSITY] = intensity;
    values[XM_PARAM_LIPSTICK_R] = lipColors[lipstick][0]; values[XM_PARAM_LIPSTICK_G] = lipColors[lipstick][1];
    values[XM_PARAM_LIPSTICK_B] = lipColors[lipstick][2]; values[XM_PARAM_LIPSTICK_A] = lipColors[lipstick][3];
    values[XM_PARAM_LIPSTICK_STRENGTH] = lipstick ? strength : 0;
    xm_params params = {sizeof(params), values, XM_PARAM_COUNT,
                       [style[@"key"] UTF8String], [style[@"filter"] UTF8String]};
    if (xm_desktop_engine_set_params(engine, &params) == XM_OK) return YES;
    NSLog(@"SnapBeauty parameters: %s", xm_desktop_last_error(engine));
    return NO;
}

static void ApplyExtraEffects(xm_desktop_engine *engine, BOOL malePreset, NSInteger blush, NSInteger brow, NSInteger eye,
                              NSInteger lowLight, NSInteger bgBlur, NSInteger studio, NSInteger chroma) {
    if (!engine) return;
    if (blush > 0 && blush < (NSInteger)(sizeof(kBlushIds) / sizeof(kBlushIds[0]))) {
        xm_desktop_engine_set_blush(engine, kBlushIds[blush], !malePreset && blush == 1 ? 0.70f : 0.65f);
    } else {
        xm_desktop_engine_set_blush(engine, NULL, 0.0f);
    }
    if (brow > 0 && brow < (NSInteger)(sizeof(kBrowIds) / sizeof(kBrowIds[0]))) {
        xm_desktop_engine_set_eyebrow(engine, kBrowIds[brow], 0.65f);
    } else {
        xm_desktop_engine_set_eyebrow(engine, NULL, 0.0f);
    }
    xm_eye_makeup em;
    if (eye >= 1 && eye <= 6) {
        xm_eye_makeup_preset(&em, kEyePresetIds[eye - 1], 0.70f);
    } else if (eye >= 7 && eye <= 12) {
        xm_eye_makeup_lens_only(&em, kLensIds[eye - 7], 0.75f);
    } else {
        xm_eye_makeup_off(&em);
    }
    xm_desktop_engine_set_eye_makeup(engine, &em);

    xm_low_light ll;
    if (lowLight == 1) xm_low_light_auto(&ll);
    else if (lowLight == 2) xm_low_light_night(&ll);
    else if (lowLight == 3) xm_low_light_backlit(&ll);
    else xm_low_light_off(&ll);
    xm_desktop_engine_set_low_light(engine, &ll);

    if (bgBlur == 1) xm_desktop_engine_set_virtual_background_blur(engine, 0.72f);
    else xm_desktop_engine_clear_virtual_background(engine);

    xm_studio_lighting sl;
    xm_studio_lighting_off(&sl);
    if (studio == 1) {
        sl.bg_dim = 0.45f; sl.bg_desaturate = 0.18f; sl.fg_lift = 0.22f; sl.rim_light = 0.45f;
    } else if (studio == 2) {
        sl.bg_dim = 0.35f; sl.bg_desaturate = 0.30f; sl.bg_warmth = -0.55f;
        sl.fg_lift = 0.18f; sl.rim_light = 0.55f; sl.rim_angle_deg = 25.0f;
        sl.rim_color_r = 1.0f; sl.rim_color_g = 0.88f; sl.rim_color_b = 0.70f;
    } else if (studio == 3) {
        sl.bg_dim = 0.25f; sl.bg_desaturate = 0.95f; sl.fg_lift = 0.12f;
        sl.rim_light = 0.30f; sl.rim_angle_deg = 45.0f;
        sl.rim_color_r = 1.0f; sl.rim_color_g = 0.95f; sl.rim_color_b = 0.88f;
    }
    xm_desktop_engine_set_studio_lighting(engine, &sl);

    xm_chroma_key ck;
    if (chroma == 1) xm_chroma_key_green_screen(&ck);
    else if (chroma == 2) xm_chroma_key_blue_screen(&ck);
    else xm_chroma_key_off(&ck);
    xm_desktop_engine_set_chroma_key(engine, &ck);
}

@interface CameraPreview : NSObject <NSApplicationDelegate, AVCaptureVideoDataOutputSampleBufferDelegate>
@end

@implementation CameraPreview {
    NSWindow *_window;
    NSImageView *_preview;
    NSTextField *_status;
    NSSegmentedControl *_genderSwitch;
    NSButton *_aboutBtn;
    NSVisualEffectView *_bottomBar;
    NSButton *_toggleBarBtn;
    NSButton *_compareBtn;
    NSPopUpButton *_makeupPicker;
    NSPopUpButton *_lipPicker;
    NSSlider *_lipSlider;
    NSPopUpButton *_blushPicker;
    NSPopUpButton *_browPicker;
    NSPopUpButton *_eyePicker;
    NSPopUpButton *_lowLightPicker;
    NSPopUpButton *_bgPicker;
    NSPopUpButton *_studioPicker;
    NSPopUpButton *_chromaPicker;
    NSPopUpButton *_avatarPicker;
    NSPopUpButton *_avatarModePicker;
    NSDictionary *_avatarModelSpec;
    NSString *_cachedBlendshapePath;
    uint64_t _avatarLoadGen;
    NSDictionary *_dawnStyle;
    float _lipLevels[6];
    BOOL _malePreset;
    BOOL _barCollapsed;
    BOOL _showOriginal;
    AVCaptureSession *_session;
    dispatch_queue_t _captureQueue;
    dispatch_semaphore_t _presentationSlot;
    xm_desktop_engine *_engine;
    BOOL _engineReady;
    NSInteger _activeModules;
}

- (NSPopUpButton *)makeCompactPickerWithTitles:(NSArray<NSString *> *)titles label:(NSString *)label {
    NSPopUpButton *picker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    picker.controlSize = NSControlSizeSmall;
    picker.font = [NSFont systemFontOfSize:11];
    [picker addItemsWithTitles:titles];
    picker.accessibilityLabel = label;
    picker.target = self;
    picker.action = @selector(selectExtraEffects:);
    picker.enabled = NO;
    return picker;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [[DemoAnalytics shared] trackAppLaunch];
    _activeModules = 4;
    _captureQueue = dispatch_queue_create("ai.snapbeauty.samples.camera", DISPATCH_QUEUE_SERIAL);
    _presentationSlot = dispatch_semaphore_create(1);
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 560)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                    NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
                                            backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"SnapBeauty macOS Samples";
    _window.minSize = NSMakeSize(640, 360);
    _window.releasedWhenClosed = NO;

    NSView *content = _window.contentView;
    content.wantsLayer = YES;
    content.layer.backgroundColor = [NSColor colorWithRed:0.063 green:0.075 blue:0.067 alpha:1.0].CGColor;

    _preview = [[NSImageView alloc] init];
    _preview.imageScaling = NSImageScaleProportionallyUpOrDown;
    NSClickGestureRecognizer *tap = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(toggleBottomBar:)];
    [_preview addGestureRecognizer:tap];

    NSVisualEffectView *statusPill = [[NSVisualEffectView alloc] init];
    statusPill.material = NSVisualEffectMaterialHUDWindow;
    statusPill.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    statusPill.state = NSVisualEffectStateActive;
    statusPill.wantsLayer = YES; statusPill.layer.cornerRadius = 13; statusPill.layer.masksToBounds = YES;
    _status = [NSTextField labelWithString:@"Opening camera…"];
    _status.font = [NSFont systemFontOfSize:11];
    _status.textColor = [NSColor whiteColor];
    _status.translatesAutoresizingMaskIntoConstraints = NO;
    [statusPill addSubview:_status];

    _genderSwitch = [NSSegmentedControl segmentedControlWithLabels:@[@"女生", @"男生"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(switchGender:)];
    _genderSwitch.selectedSegment = 0;
    _genderSwitch.controlSize = NSControlSizeSmall;
    _genderSwitch.accessibilityLabel = @"男女预设切换";

    _aboutBtn = [NSButton buttonWithTitle:@"关于·试用" target:self action:@selector(openAbout:)];
    _aboutBtn.bezelStyle = NSBezelStyleInline;
    _aboutBtn.controlSize = NSControlSizeSmall;

    _toggleBarBtn = [NSButton buttonWithTitle:@"收起 ↓" target:self action:@selector(toggleBottomBar:)];
    _toggleBarBtn.bezelStyle = NSBezelStyleInline;
    _toggleBarBtn.controlSize = NSControlSizeSmall;

    _compareBtn = [NSButton buttonWithTitle:@"原图对比" target:self action:@selector(toggleOriginal:)];
    _compareBtn.bezelStyle = NSBezelStyleInline;
    _compareBtn.buttonType = NSButtonTypePushOnPushOff;
    _compareBtn.controlSize = NSControlSizeSmall;

    _bottomBar = [[NSVisualEffectView alloc] init];
    _bottomBar.material = NSVisualEffectMaterialHUDWindow;
    _bottomBar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    _bottomBar.state = NSVisualEffectStateActive;
    _bottomBar.wantsLayer = YES; _bottomBar.layer.cornerRadius = 16; _bottomBar.layer.masksToBounds = YES;

    _makeupPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _makeupPicker.controlSize = NSControlSizeSmall;
    [_makeupPicker addItemWithTitle:@"无妆"];
    _makeupPicker.accessibilityLabel = @"妆容";
    _makeupPicker.target = self;
    _makeupPicker.action = @selector(selectMakeup:);
    _makeupPicker.enabled = NO;
    for (int i = 0; i < 6; ++i) _lipLevels[i] = 0.6f;
    _lipPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _lipPicker.controlSize = NSControlSizeSmall;
    [_lipPicker addItemsWithTitles:@[@"无口红", @"珊瑚色", @"西柚色", @"豆沙粉", @"元气橘", @"复古红"]];
    _lipPicker.target = self; _lipPicker.action = @selector(selectLipstick:); _lipPicker.accessibilityLabel = @"口红";
    _lipPicker.enabled = NO;
    _lipSlider = [NSSlider sliderWithValue:0.6 minValue:0 maxValue:1 target:self action:@selector(changeLipstick:)];
    _lipSlider.controlSize = NSControlSizeSmall;
    _lipSlider.accessibilityLabel = @"口红强度"; _lipSlider.enabled = NO;

    _blushPicker = [self makeCompactPickerWithTitles:@[@"腮红:关", @"蜜桃", @"杏橘", @"玫瑰", @"莓果", @"晒伤", @"微醺"] label:@"腮红"];
    _browPicker = [self makeCompactPickerWithTitles:@[@"眉毛:关", @"自然眉", @"柔雾眉", @"野生眉", @"挑眉", @"细弯眉", @"英气眉"] label:@"眉毛"];
    _eyePicker = [self makeCompactPickerWithTitles:@[@"眼妆:关", @"日常眼妆", @"甜美眼妆", @"烟熏眼妆", @"派对眼妆", @"清冷眼妆", @"森系眼妆",
                                                     @"美瞳·琥珀棕", @"美瞳·奶茶棕", @"美瞳·雾感灰", @"美瞳·榛果金", @"美瞳·海洋蓝", @"美瞳·橄榄绿"] label:@"眼妆与美瞳"];
    _lowLightPicker = [self makeCompactPickerWithTitles:@[@"暗光:关", @"智能暗光", @"夜播增强", @"逆光补光"] label:@"暗光增强"];
    _bgPicker = [self makeCompactPickerWithTitles:@[@"背景:关", @"背景虚化"] label:@"虚拟背景"];
    _studioPicker = [self makeCompactPickerWithTitles:@[@"追光:关", @"影棚主光", @"冷调电影", @"焦点留色"] label:@"人像追光"];
    _chromaPicker = [self makeCompactPickerWithTitles:@[@"绿幕:关", @"绿幕抠像", @"蓝幕抠像"] label:@"绿幕抠像"];
    _avatarPicker = [self makeCompactPickerWithTitles:@[@"3D头像:关"] label:@"3D头像"];
    _avatarPicker.action = @selector(selectAvatar:);
    _avatarModePicker = [self makeCompactPickerWithTitles:@[@"AR头套", @"背景替换"] label:@"3D头像模式"];
    _avatarModePicker.action = @selector(selectAvatar:);

    NSStackView *extraRow = [NSStackView stackViewWithViews:@[_blushPicker, _browPicker, _eyePicker, _lowLightPicker, _bgPicker, _studioPicker, _chromaPicker, _avatarPicker, _avatarModePicker]];
    extraRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    extraRow.alignment = NSLayoutAttributeCenterY;
    extraRow.distribution = NSStackViewDistributionFill;
    extraRow.spacing = 6;
    extraRow.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *view in @[_makeupPicker, _lipPicker, _lipSlider, _compareBtn, extraRow]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [_bottomBar addSubview:view];
    }
    for (NSView *view in @[_preview, statusPill, _aboutBtn, _genderSwitch, _toggleBarBtn, _bottomBar]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_preview.topAnchor constraintEqualToAnchor:content.topAnchor],
        [_preview.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [_preview.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [_preview.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],

        [statusPill.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [statusPill.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [_status.topAnchor constraintEqualToAnchor:statusPill.topAnchor constant:5],
        [_status.bottomAnchor constraintEqualToAnchor:statusPill.bottomAnchor constant:-5],
        [_status.leadingAnchor constraintEqualToAnchor:statusPill.leadingAnchor constant:10],
        [_status.trailingAnchor constraintEqualToAnchor:statusPill.trailingAnchor constant:-10],

        [_genderSwitch.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [_genderSwitch.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [_aboutBtn.centerYAnchor constraintEqualToAnchor:_genderSwitch.centerYAnchor],
        [_aboutBtn.trailingAnchor constraintEqualToAnchor:_genderSwitch.leadingAnchor constant:-8],

        [_toggleBarBtn.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        [_toggleBarBtn.bottomAnchor constraintEqualToAnchor:_bottomBar.topAnchor constant:-6],

        [_bottomBar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [_bottomBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [_bottomBar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-10],
        [_bottomBar.heightAnchor constraintEqualToConstant:72],

        [_makeupPicker.leadingAnchor constraintEqualToAnchor:_bottomBar.leadingAnchor constant:12],
        [_makeupPicker.topAnchor constraintEqualToAnchor:_bottomBar.topAnchor constant:8],
        [_lipPicker.leadingAnchor constraintEqualToAnchor:_makeupPicker.trailingAnchor constant:10],
        [_lipPicker.centerYAnchor constraintEqualToAnchor:_makeupPicker.centerYAnchor],
        [_lipSlider.leadingAnchor constraintEqualToAnchor:_lipPicker.trailingAnchor constant:8],
        [_lipSlider.centerYAnchor constraintEqualToAnchor:_makeupPicker.centerYAnchor],
        [_lipSlider.widthAnchor constraintEqualToConstant:110],
        [_compareBtn.trailingAnchor constraintEqualToAnchor:_bottomBar.trailingAnchor constant:-12],
        [_compareBtn.centerYAnchor constraintEqualToAnchor:_makeupPicker.centerYAnchor],

        [extraRow.leadingAnchor constraintEqualToAnchor:_bottomBar.leadingAnchor constant:12],
        [extraRow.trailingAnchor constraintLessThanOrEqualToAnchor:_bottomBar.trailingAnchor constant:-12],
        [extraRow.bottomAnchor constraintEqualToAnchor:_bottomBar.bottomAnchor constant:-8]
    ]];
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    dispatch_async(_captureQueue, ^{
        const char *assets = getenv("SNAPBEAUTY_ASSETS");
        NSString *bundledAssets = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Assets"];
        if (!assets || !*assets) assets = bundledAssets.fileSystemRepresentation;
        NSString *bundledLicense = [NSBundle.mainBundle pathForResource:@"snapbeauty" ofType:@"license"];
        if (initialize_license(NULL, bundledLicense.fileSystemRepresentation)) {
            xm_desktop_options options = {sizeof(options), assets};
            if (xm_desktop_engine_create(&options, &self->_engine) == XM_OK) {
                xm_desktop_engine_set_max_faces(self->_engine, 2);
                const char *handBundleEnv = getenv("SNAPBEAUTY_HAND_BUNDLE");
                if (handBundleEnv && *handBundleEnv) {
                    xm_desktop_engine_set_hand_bundle(self->_engine, handBundleEnv);
                }
                self->_engineReady = RegisterHostFilters(self->_engine, [NSString stringWithUTF8String:assets]) &&
                    ApplyParameters(self->_engine, NO, nil, 0, 0);
            } else {
                NSLog(@"SnapBeauty engine: %s", xm_desktop_last_error(NULL));
            }
        }
        NSArray<NSDictionary *> *styles = self->_engineReady ?
            LoadMakeupStyles([NSString stringWithUTF8String:assets]) : @[];
        NSDictionary *avatarManifest = nil;
        NSString *avatarManifestPath = [[NSString stringWithUTF8String:assets] stringByAppendingPathComponent:@"avatar/manifest.json"];
        NSData *avatarData = [NSData dataWithContentsOfFile:avatarManifestPath];
        if (avatarData) {
            id parsed = [NSJSONSerialization JSONObjectWithData:avatarData options:0 error:NULL];
            if ([parsed isKindOfClass:NSDictionary.class]) avatarManifest = parsed;
        }
        NSDictionary *avatarModel = [avatarManifest[@"model"] isKindOfClass:NSDictionary.class] ? avatarManifest[@"model"] : nil;
        NSArray *avatarList = [avatarManifest[@"avatars"] isKindOfClass:NSArray.class] ? avatarManifest[@"avatars"] : @[];
        NSDictionary *dawn = nil;
        for (NSDictionary *style in styles) {
            if ([style[@"key"] isEqualToString:@"dawn"]) { dawn = style; break; }
        }
        self->_dawnStyle = dawn;
        if (dawn) self->_engineReady = ApplyParameters(self->_engine, NO, dawn, 0, 0);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_avatarModelSpec = avatarModel;
            for (NSDictionary *style in styles) {
                [self->_makeupPicker addItemWithTitle:style[@"name"]];
                self->_makeupPicker.itemArray.lastObject.representedObject = style;
            }
            for (id item in avatarList) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *name = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : item[@"id"];
                if (name.length > 0) {
                    [self->_avatarPicker addItemWithTitle:name];
                    self->_avatarPicker.itemArray.lastObject.representedObject = item;
                }
            }
            self->_makeupPicker.enabled = styles.count > 0;
            self->_lipPicker.enabled = self->_engineReady;
            for (NSPopUpButton *picker in @[self->_blushPicker, self->_browPicker, self->_eyePicker,
                                            self->_lowLightPicker, self->_bgPicker, self->_studioPicker,
                                            self->_chromaPicker, self->_avatarPicker, self->_avatarModePicker]) {
                picker.enabled = self->_engineReady;
            }
            if (dawn) [self->_makeupPicker selectItemWithTitle:dawn[@"name"]];
            [self->_blushPicker selectItemAtIndex:self->_malePreset ? 0 : 1];
            [self selectExtraEffects:nil];
            [self requestCamera];
        });
    });
}

- (void)openAbout:(id)sender {
    (void)sender;
    [[DemoAnalytics shared] showAboutModalForWindow:_window];
}

- (void)updateActiveModuleCount {
    NSInteger c = 3; // skin_beauty + face_reshape + retouch defaults
    if (_makeupPicker.indexOfSelectedItem > 0 || _lipPicker.indexOfSelectedItem > 0 ||
        _blushPicker.indexOfSelectedItem > 0 || _browPicker.indexOfSelectedItem > 0 ||
        _eyePicker.indexOfSelectedItem > 0) c += 1;
    if (_bgPicker.indexOfSelectedItem > 0 || _chromaPicker.indexOfSelectedItem > 0) c += 1;
    if (_avatarPicker.indexOfSelectedItem > 0) c += 1;
    _activeModules = c;
}

- (void)toggleBottomBar:(id)sender {
    (void)sender;
    _barCollapsed = !_barCollapsed;
    _bottomBar.hidden = _barCollapsed;
    _toggleBarBtn.title = _barCollapsed ? @"展开美颜 ↑" : @"收起 ↓";
}

- (void)toggleOriginal:(NSButton *)sender {
    BOOL orig = sender.state == NSControlStateValueOn;
    dispatch_async(_captureQueue, ^{ self->_showOriginal = orig; });
}

- (void)switchGender:(NSSegmentedControl *)sender {
    _malePreset = sender.selectedSegment == 1;
    [[DemoAnalytics shared] trackFeatureTryModule:@"skin_beauty" preset:_malePreset ? @"male_preset" : @"female_preset"];
    if (_malePreset) {
        [_makeupPicker selectItemAtIndex:0];
        [_lipPicker selectItemAtIndex:1];
        _lipLevels[1] = 0.26f;
        _lipSlider.enabled = YES; _lipSlider.floatValue = 0.26f;
    } else {
        if (_dawnStyle) [_makeupPicker selectItemWithTitle:_dawnStyle[@"name"]];
        [_lipPicker selectItemAtIndex:0];
        _lipSlider.enabled = NO; _lipSlider.floatValue = 0.6f;
    }
    [_blushPicker selectItemAtIndex:_malePreset ? 0 : 1];
    for (NSPopUpButton *picker in @[_browPicker, _eyePicker, _lowLightPicker, _bgPicker, _studioPicker, _chromaPicker, _avatarPicker, _avatarModePicker]) {
        [picker selectItemAtIndex:0];
    }
    [self selectMakeup:_makeupPicker];
    [self selectExtraEffects:nil];
    [self selectAvatar:nil];
}

static NSString *EnsureAvatarFileCached(NSString *itemId, NSString *urlStr, NSString *sha256) {
    if (itemId.length == 0 || urlStr.length == 0) return nil;
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject ?: NSTemporaryDirectory();
    NSString *dir = [caches stringByAppendingPathComponent:@"SnapBeautySamples/avatar"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *rev = sha256.length >= 12 ? [sha256 substringToIndex:12] : @"v1";
    NSString *target = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_%@.bundle", itemId, rev]];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:target error:nil];
    if (attrs && [attrs fileSize] > 0) return target;
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return nil;
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (data.length == 0) return nil;
    NSString *part = [target stringByAppendingString:@".part"];
    if (![data writeToFile:part atomically:YES]) return nil;
    [NSFileManager.defaultManager removeItemAtPath:target error:nil];
    if (![NSFileManager.defaultManager moveItemAtPath:part toPath:target error:nil]) {
        [NSFileManager.defaultManager removeItemAtPath:part error:nil];
        return nil;
    }
    return target;
}

- (void)selectAvatar:(id)sender {
    (void)sender;
    NSDictionary *spec = _avatarPicker.selectedItem.representedObject;
    xm_avatar_mode mode = _avatarModePicker.indexOfSelectedItem == 1 ? XM_AVATAR_REPLACE_BG : XM_AVATAR_HEAD_OVERLAY;
    [self updateActiveModuleCount];
    uint64_t gen = ++_avatarLoadGen;
    if (![spec isKindOfClass:NSDictionary.class]) {
        dispatch_async(_captureQueue, ^{
            if (self->_engine) xm_desktop_engine_clear_avatar(self->_engine);
        });
        return;
    }
    NSDictionary *modelSpec = _avatarModelSpec;
    NSString *packId = [spec[@"id"] isKindOfClass:NSString.class] ? spec[@"id"] : @"";
    if (packId.length > 0 && sender != nil) {
        [[DemoAnalytics shared] trackFeatureTryModule:@"avatar_3d" preset:packId];
    }
    NSString *packUrl = [spec[@"archiveUrl"] isKindOfClass:NSString.class] ? spec[@"archiveUrl"] : @"";
    NSString *packSha = [spec[@"archiveSha256"] isKindOfClass:NSString.class] ? spec[@"archiveSha256"] : @"";
    NSString *modelId = [modelSpec[@"id"] isKindOfClass:NSString.class] ? modelSpec[@"id"] : @"snapbeauty_blendshape";
    NSString *modelUrl = [modelSpec[@"bundleUrl"] isKindOfClass:NSString.class] ? modelSpec[@"bundleUrl"] : @"";
    NSString *modelSha = [modelSpec[@"bundleSha256"] isKindOfClass:NSString.class] ? modelSpec[@"bundleSha256"] : @"";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *modelPath = EnsureAvatarFileCached(modelId, modelUrl, modelSha);
        NSString *packPath = EnsureAvatarFileCached(packId, packUrl, packSha);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_avatarLoadGen) return;
            dispatch_async(self->_captureQueue, ^{
                if (!self->_engine) return;
                if (modelPath.length > 0 && ![modelPath isEqualToString:self->_cachedBlendshapePath]) {
                    self->_cachedBlendshapePath = modelPath;
                    xm_desktop_engine_set_blendshape_model_path(self->_engine, modelPath.fileSystemRepresentation);
                }
                if (packPath.length > 0) {
                    xm_desktop_engine_set_avatar_asset(self->_engine, packPath.fileSystemRepresentation, mode);
                } else {
                    xm_desktop_engine_clear_avatar(self->_engine);
                }
            });
        });
    });
}

- (void)selectExtraEffects:(id)sender {
    BOOL male = _malePreset;
    NSInteger blush = _blushPicker.indexOfSelectedItem;
    NSInteger brow = _browPicker.indexOfSelectedItem;
    NSInteger eye = _eyePicker.indexOfSelectedItem;
    NSInteger lowLight = _lowLightPicker.indexOfSelectedItem;
    NSInteger bgBlur = _bgPicker.indexOfSelectedItem;
    NSInteger studio = _studioPicker.indexOfSelectedItem;
    NSInteger chroma = _chromaPicker.indexOfSelectedItem;
    [self updateActiveModuleCount];
    if (sender == _blushPicker && blush > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"makeup" preset:[NSString stringWithFormat:@"blush_%ld", (long)blush]];
    else if (sender == _browPicker && brow > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"makeup" preset:[NSString stringWithFormat:@"brow_%ld", (long)brow]];
    else if (sender == _eyePicker && eye > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"makeup" preset:[NSString stringWithFormat:@"eye_%ld", (long)eye]];
    else if (sender == _lowLightPicker && lowLight > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"retouch" preset:[NSString stringWithFormat:@"lowlight_%ld", (long)lowLight]];
    else if (sender == _bgPicker && bgBlur > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"segmentation" preset:@"blur"];
    else if (sender == _studioPicker && studio > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"retouch" preset:[NSString stringWithFormat:@"studio_%ld", (long)studio]];
    else if (sender == _chromaPicker && chroma > 0) [[DemoAnalytics shared] trackFeatureTryModule:@"segmentation" preset:chroma == 1 ? @"chroma_green" : @"chroma_blue"];
    dispatch_async(_captureQueue, ^{
        ApplyExtraEffects(self->_engine, male, blush, brow, eye, lowLight, bgBlur, studio, chroma);
    });
}

- (void)selectMakeup:(NSPopUpButton *)sender {
    NSDictionary *style = sender.selectedItem.representedObject;
    NSInteger lip = _lipPicker.indexOfSelectedItem; float strength = _lipLevels[lip];
    BOOL male = _malePreset;
    [self updateActiveModuleCount];
    if ([style isKindOfClass:NSDictionary.class] && [style[@"key"] isKindOfClass:NSString.class]) {
        [[DemoAnalytics shared] trackFeatureTryModule:@"makeup" preset:style[@"key"]];
    } else if (lip > 0) {
        [[DemoAnalytics shared] trackFeatureTryModule:@"makeup" preset:[NSString stringWithFormat:@"lipstick_%ld", (long)lip]];
    }
    dispatch_async(_captureQueue, ^{ self->_engineReady = ApplyParameters(self->_engine, male, style, lip, strength); });
}

- (void)selectLipstick:(NSPopUpButton *)sender {
    NSInteger lip = sender.indexOfSelectedItem;
    _lipSlider.enabled = lip > 0; _lipSlider.floatValue = _lipLevels[lip];
    [self selectMakeup:_makeupPicker];
}

- (void)changeLipstick:(NSSlider *)sender {
    _lipLevels[_lipPicker.indexOfSelectedItem] = sender.floatValue;
    [self selectMakeup:_makeupPicker];
}

- (void)requestCamera {
    AVAuthorizationStatus access = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (access == AVAuthorizationStatusAuthorized) {
        dispatch_async(_captureQueue, ^{ [self startCamera]; });
    } else if (access == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
            if (granted) {
                dispatch_async(self->_captureQueue, ^{ [self startCamera]; });
            } else {
                [[DemoAnalytics shared] trackCameraReadyWithStatus:@"permission_denied" errorCode:@"camera_permission_denied" width:0 height:0];
                [self showStatus:@"Allow camera access in System Settings."];
            }
        }];
    } else {
        [[DemoAnalytics shared] trackCameraReadyWithStatus:@"permission_denied" errorCode:@"camera_permission_denied" width:0 height:0];
        [self showStatus:@"Allow camera access in System Settings."];
    }
}

- (void)showStatus:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{ self->_status.stringValue = text; });
}

- (void)startCamera {
    AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    if (!device) {
        [[DemoAnalytics shared] trackCameraReadyWithStatus:@"init_error" errorCode:@"no_camera_device" width:0 height:0];
        [self showStatus:@"No camera found."];
        return;
    }
    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
    AVCaptureSession *session = [[AVCaptureSession alloc] init];
    AVCaptureVideoDataOutput *output = [[AVCaptureVideoDataOutput alloc] init];
    if (!input || ![session canAddInput:input] || ![session canAddOutput:output]) {
        [[DemoAnalytics shared] trackCameraReadyWithStatus:@"init_error" errorCode:@"camera_open_failed" width:0 height:0];
        [self showStatus:@"Cannot open the camera."];
        if (error) NSLog(@"Camera: %@", error.localizedDescription);
        return;
    }
    if ([session canSetSessionPreset:AVCaptureSessionPreset1280x720]) {
        session.sessionPreset = AVCaptureSessionPreset1280x720;
    }
    output.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)};
    output.alwaysDiscardsLateVideoFrames = YES;
    [output setSampleBufferDelegate:self queue:_captureQueue];
    [session addInput:input];
    [session addOutput:output];
    _session = session;
    [_session startRunning];
    [self showStatus:!_session.running ? @"Cannot start the camera." :
        (_engineReady ? @"Camera preview" : @"Camera preview · SDK unavailable")];
}

- (void)captureOutput:(AVCaptureOutput *)capture didOutputSampleBuffer:(CMSampleBufferRef)sample
       fromConnection:(AVCaptureConnection *)connection {
    (void)capture;
    (void)connection;
    CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
    if (!buffer || dispatch_semaphore_wait(_presentationSlot, DISPATCH_TIME_NOW) != 0) return;
    if (CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        dispatch_semaphore_signal(_presentationSlot);
        return;
    }

    size_t width = CVPixelBufferGetWidth(buffer);
    size_t height = CVPixelBufferGetHeight(buffer);
    size_t stride = CVPixelBufferGetBytesPerRow(buffer);
    const uint8_t *input = CVPixelBufferGetBaseAddress(buffer);
    CGImageRef image = NULL;
    if (input && width && height && width <= 4096 && height <= 4096 && stride >= width * 4 && stride <= INT32_MAX) {
        NSMutableData *output = [NSMutableData dataWithLength:width * height * 4];
        int64_t t0 = (int64_t)clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        xm_desktop_frame frame = {sizeof(frame), input, (int32_t)width, (int32_t)height, (int32_t)stride,
                                  XM_PIXEL_BGRA8, t0, output.mutableBytes, (int32_t)(width * 4)};
        BOOL processed = !_showOriginal && _engineReady && xm_desktop_process(_engine, &frame, NULL) == XM_OK;
        double procMs = (double)((int64_t)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        [[DemoAnalytics shared] trackCameraReadyWithStatus:@"ok" errorCode:@"none" width:(NSInteger)width height:(NSInteger)height];
        [[DemoAnalytics shared] recordFrameSampleMs:procMs activeModules:_activeModules];
        CFDataRef data = processed ? CFBridgingRetain(output) : CFDataCreate(NULL, input, (CFIndex)(stride * height));
        CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
        CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
        image = CGImageCreate(width, height, 8, 32, processed ? width * 4 : stride, color,
                             kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, provider, NULL,
                             true, kCGRenderingIntentDefault);
        CGColorSpaceRelease(color);
        CGDataProviderRelease(provider);
        CFRelease(data);
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);

    dispatch_async(dispatch_get_main_queue(), ^{
        if (image) {
            self->_preview.image = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
            CGImageRelease(image);
        }
        dispatch_semaphore_signal(self->_presentationSlot);
    });
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (void)applicationDidHide:(NSNotification *)notification {
    (void)notification;
    [[DemoAnalytics shared] trackSessionDepth];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [[DemoAnalytics shared] trackSessionDepth];
    dispatch_sync(_captureQueue, ^{
        [self->_session stopRunning];
        self->_engineReady = NO;
        xm_desktop_engine_destroy(self->_engine);
        self->_engine = NULL;
        xm_desktop_shutdown();
    });
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        CameraPreview *delegate = [[CameraPreview alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
