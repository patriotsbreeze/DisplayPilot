#import "CPrivateAPI.h"
#import <dlfcn.h>

// Every private symbol is resolved at runtime so a missing API degrades a
// feature instead of crashing the app at launch.

#pragma mark - DisplayServices

static void *DPDisplayServicesHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
    });
    return handle;
}

typedef int (*DSGetBrightnessFn)(CGDirectDisplayID, float *);
typedef int (*DSSetBrightnessFn)(CGDirectDisplayID, float);
typedef bool (*DSCanChangeBrightnessFn)(CGDirectDisplayID);
typedef void (*DSBrightnessChangedFn)(CGDirectDisplayID, double);

BOOL DPNativeBrightnessSupported(CGDirectDisplayID display) {
    void *h = DPDisplayServicesHandle();
    if (!h) return NO;
    DSCanChangeBrightnessFn can = (DSCanChangeBrightnessFn)dlsym(h, "DisplayServicesCanChangeBrightness");
    if (can && !can(display)) return NO;
    float value = 0;
    return DPGetNativeBrightness(display, &value);
}

BOOL DPGetNativeBrightness(CGDirectDisplayID display, float *outValue) {
    void *h = DPDisplayServicesHandle();
    if (!h) return NO;
    DSGetBrightnessFn get = (DSGetBrightnessFn)dlsym(h, "DisplayServicesGetBrightness");
    if (!get) return NO;
    return get(display, outValue) == 0;
}

BOOL DPSetNativeBrightness(CGDirectDisplayID display, float value) {
    void *h = DPDisplayServicesHandle();
    if (!h) return NO;
    DSSetBrightnessFn set = (DSSetBrightnessFn)dlsym(h, "DisplayServicesSetBrightness");
    if (!set) return NO;
    BOOL ok = set(display, value) == 0;
    DSBrightnessChangedFn changed = (DSBrightnessChangedFn)dlsym(h, "DisplayServicesBrightnessChanged");
    if (ok && changed) changed(display, (double)value);
    return ok;
}

#pragma mark - SkyLight display enable

typedef CGError (*CGSConfigureDisplayEnabledFn)(CGDisplayConfigRef, CGDirectDisplayID, bool);

static CGSConfigureDisplayEnabledFn DPConfigureEnabledFn(void) {
    static CGSConfigureDisplayEnabledFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (CGSConfigureDisplayEnabledFn)dlsym(RTLD_DEFAULT, "CGSConfigureDisplayEnabled");
        if (!fn) {
            void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
            if (sl) {
                fn = (CGSConfigureDisplayEnabledFn)dlsym(sl, "SLSConfigureDisplayEnabled");
                if (!fn) fn = (CGSConfigureDisplayEnabledFn)dlsym(sl, "CGSConfigureDisplayEnabled");
            }
        }
    });
    return fn;
}

BOOL DPDisplayEnableSupported(void) {
    return DPConfigureEnabledFn() != NULL;
}

BOOL DPSetDisplayEnabled(CGDirectDisplayID display, BOOL enabled) {
    CGSConfigureDisplayEnabledFn fn = DPConfigureEnabledFn();
    if (!fn) return NO;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return NO;
    CGError err = fn(config, display, enabled ? true : false);
    if (err != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return NO;
    }
    return CGCompleteDisplayConfiguration(config, kCGConfigureForSession) == kCGErrorSuccess;
}

#pragma mark - MonitorPanel rotation

@protocol DPMPDisplay <NSObject>
- (int)displayID;
- (int)orientation;
- (void)setOrientation:(int)orientation;
- (BOOL)canChangeOrientation;
@end

@protocol DPMPDisplayMgr <NSObject>
- (NSArray *)displays;
- (id)displayWithID:(int)displayID;
@end

static id<DPMPDisplay> DPMonitorPanelDisplay(CGDirectDisplayID display) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/MonitorPanel.framework"] load];
    });
    Class mgrClass = NSClassFromString(@"MPDisplayMgr");
    if (!mgrClass) return nil;
    id<DPMPDisplayMgr> mgr = [[mgrClass alloc] init];
    if (!mgr) return nil;
    if ([mgr respondsToSelector:@selector(displayWithID:)]) {
        id d = [mgr displayWithID:(int)display];
        if (d) return d;
    }
    if ([mgr respondsToSelector:@selector(displays)]) {
        for (id<DPMPDisplay> d in [mgr displays]) {
            if ([d respondsToSelector:@selector(displayID)] && (CGDirectDisplayID)[d displayID] == display) {
                return d;
            }
        }
    }
    return nil;
}

BOOL DPCanRotate(CGDirectDisplayID display) {
    id<DPMPDisplay> d = DPMonitorPanelDisplay(display);
    if (!d) return NO;
    if ([d respondsToSelector:@selector(canChangeOrientation)]) return [d canChangeOrientation];
    return [d respondsToSelector:@selector(setOrientation:)];
}

int DPGetRotation(CGDirectDisplayID display) {
    double rotation = CGDisplayRotation(display);
    if (rotation >= 0) return ((int)rotation) % 360;
    id<DPMPDisplay> d = DPMonitorPanelDisplay(display);
    if (d && [d respondsToSelector:@selector(orientation)]) return [d orientation];
    return -1;
}

BOOL DPSetRotation(CGDirectDisplayID display, int degrees) {
    id<DPMPDisplay> d = DPMonitorPanelDisplay(display);
    if (!d || ![d respondsToSelector:@selector(setOrientation:)]) return NO;
    [d setOrientation:degrees];
    return YES;
}

#pragma mark - CoreDisplay info

typedef CFDictionaryRef (*CoreDisplayInfoFn)(CGDirectDisplayID);

NSDictionary *DPDisplayInfoDictionary(CGDirectDisplayID display) {
    static CoreDisplayInfoFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY);
        if (!h) h = dlopen("/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY);
        if (h) fn = (CoreDisplayInfoFn)dlsym(h, "CoreDisplay_DisplayCreateInfoDictionary");
    });
    if (!fn) return nil;
    CFDictionaryRef dict = fn(display);
    if (!dict) return nil;
    return (__bridge_transfer NSDictionary *)dict;
}

#pragma mark - CGVirtualDisplay

@class CGVirtualDisplay;

@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic, strong) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) CGPoint whitePoint;
@property (nonatomic) CGPoint redPrimary;
@property (nonatomic) CGPoint greenPrimary;
@property (nonatomic) CGPoint bluePrimary;
@property (nonatomic, copy) void (^terminationHandler)(id, CGVirtualDisplay *);
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic, strong) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

@implementation DPVirtualDisplay {
    id _display;
}

+ (BOOL)isSupported {
    return NSClassFromString(@"CGVirtualDisplay") != nil
        && NSClassFromString(@"CGVirtualDisplayDescriptor") != nil
        && NSClassFromString(@"CGVirtualDisplaySettings") != nil
        && NSClassFromString(@"CGVirtualDisplayMode") != nil;
}

- (instancetype)initWithName:(NSString *)name
               maxPixelsWide:(unsigned int)maxPixelsWide
               maxPixelsHigh:(unsigned int)maxPixelsHigh
           sizeInMillimeters:(CGSize)sizeInMillimeters
                   serialNum:(unsigned int)serialNum
                   productID:(unsigned int)productID
                    vendorID:(unsigned int)vendorID {
    if (![DPVirtualDisplay isSupported]) return nil;
    self = [super init];
    if (!self) return nil;

    CGVirtualDisplayDescriptor *descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    [descriptor setDispatchQueue:dispatch_get_main_queue()];
    descriptor.name = name;
    descriptor.maxPixelsWide = maxPixelsWide;
    descriptor.maxPixelsHigh = maxPixelsHigh;
    descriptor.sizeInMillimeters = sizeInMillimeters;
    descriptor.serialNum = serialNum;
    descriptor.productID = productID;
    descriptor.vendorID = vendorID;
    // sRGB-ish primaries / D65 white point.
    descriptor.whitePoint = CGPointMake(0.3125, 0.3291);
    descriptor.redPrimary = CGPointMake(0.6797, 0.3203);
    descriptor.greenPrimary = CGPointMake(0.2559, 0.6983);
    descriptor.bluePrimary = CGPointMake(0.1494, 0.0557);
    descriptor.terminationHandler = ^(id a, CGVirtualDisplay *d) {
        NSLog(@"[DisplayPilot] virtual display terminated");
    };

    _display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
    if (!_display || [(CGVirtualDisplay *)_display displayID] == 0) return nil;
    return self;
}

- (CGDirectDisplayID)displayID {
    return [(CGVirtualDisplay *)_display displayID];
}

- (BOOL)applyModes:(NSArray<NSValue *> *)sizes refreshRate:(double)refreshRate hiDPI:(BOOL)hiDPI {
    CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    settings.hiDPI = hiDPI ? 1 : 0;
    NSMutableArray *modes = [NSMutableArray array];
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    for (NSValue *value in sizes) {
        CGSize size = value.sizeValue;
        id mode = [[modeClass alloc] initWithWidth:(NSUInteger)size.width height:(NSUInteger)size.height refreshRate:refreshRate];
        if (mode) [modes addObject:mode];
    }
    settings.modes = modes;
    return [(CGVirtualDisplay *)_display applySettings:settings];
}

- (void)dealloc {
    _display = nil;
}

@end
