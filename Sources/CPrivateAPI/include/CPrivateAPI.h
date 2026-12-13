#ifndef CPrivateAPI_h
#define CPrivateAPI_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>

NS_ASSUME_NONNULL_BEGIN

// MARK: - IOAVService (DDC/CI over I2C on Apple Silicon)

typedef CFTypeRef IOAVServiceRef;

extern IOAVServiceRef _Nullable IOAVServiceCreateWithService(CFAllocatorRef _Nullable allocator, io_service_t service) CF_RETURNS_RETAINED;
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);

// MARK: - Native brightness (DisplayServices.framework, Apple displays)

BOOL DPNativeBrightnessSupported(CGDirectDisplayID display);
BOOL DPGetNativeBrightness(CGDirectDisplayID display, float *outValue);
BOOL DPSetNativeBrightness(CGDirectDisplayID display, float value);

// MARK: - Display connection (SkyLight)

/// Logically disconnects (or reconnects) a display without unplugging it.
BOOL DPSetDisplayEnabled(CGDirectDisplayID display, BOOL enabled);
BOOL DPDisplayEnableSupported(void);

// MARK: - Rotation (MonitorPanel.framework)

BOOL DPCanRotate(CGDirectDisplayID display);
/// Returns the rotation in degrees (0, 90, 180, 270) or -1 when unknown.
int DPGetRotation(CGDirectDisplayID display);
BOOL DPSetRotation(CGDirectDisplayID display, int degrees);

// MARK: - Display info (CoreDisplay)

/// Info dictionary (product name, EDID derived values...) or nil.
NSDictionary * _Nullable DPDisplayInfoDictionary(CGDirectDisplayID display);

// MARK: - Virtual displays (CGVirtualDisplay)

@interface DPVirtualDisplay : NSObject

@property (nonatomic, readonly) CGDirectDisplayID displayID;

+ (BOOL)isSupported;

/// Creates a virtual display. Returns nil when the system refuses.
- (nullable instancetype)initWithName:(NSString *)name
                        maxPixelsWide:(unsigned int)maxPixelsWide
                        maxPixelsHigh:(unsigned int)maxPixelsHigh
                    sizeInMillimeters:(CGSize)sizeInMillimeters
                             serialNum:(unsigned int)serialNum
                            productID:(unsigned int)productID
                             vendorID:(unsigned int)vendorID;

/// sizes: NSValue-wrapped CGSize values in *pixels*.
- (BOOL)applyModes:(NSArray<NSValue *> *)sizes refreshRate:(double)refreshRate hiDPI:(BOOL)hiDPI;

@end

NS_ASSUME_NONNULL_END

#endif /* CPrivateAPI_h */
