#ifndef CMULTITOUCH_H
#define CMULTITOUCH_H

// Minimal, reverse-engineered interface to Apple's private MultitouchSupport.framework.
// Nothing here is public API: layouts and signatures come from long-standing community
// headers and are checked at runtime (MTShimLoad fails cleanly if a symbol is missing).

#include <stdint.h>
#include <stdbool.h>

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

/// One finger contact, exactly as the framework hands it to the frame callback (96 bytes).
typedef struct {
    int32_t  frame;
    double   timestamp;
    int32_t  pathIndex;    // stays the same for one finger while it is down
    int32_t  state;        // see MTTouchState below
    int32_t  fingerID;
    int32_t  handID;
    MTVector normalized;   // position 0...1, origin at the bottom-left of the surface
    float    zTotal;       // contact size, a rough pressure proxy
    int32_t  field9;
    float    angle;
    float    majorAxis;
    float    minorAxis;
    MTVector absolute;
    int32_t  field14;
    int32_t  field15;
    float    zDensity;
} MTTouch;

enum MTTouchState {
    MTTouchStateNotTracking   = 0,
    MTTouchStateStartInRange  = 1,
    MTTouchStateHoverInRange  = 2,
    MTTouchStateMakeTouch     = 3,
    MTTouchStateTouching      = 4,
    MTTouchStateBreakTouch    = 5,
    MTTouchStateLingerInRange = 6,
    MTTouchStateOutOfRange    = 7,
};

typedef void *MTDeviceRef;

/// Called on a framework thread for every sensor frame (~90-125 Hz while fingers are down).
typedef int32_t (*MTShimFrameCallback)(MTDeviceRef device, const MTTouch *touches,
                                       int32_t count, double timestamp, int32_t frame);

/// Loads the framework and resolves every symbol. Returns NULL on success, else a static message.
const char *MTShimLoad(void);

/// Devices present when MTShimLoad ran (built-in trackpad, Magic Trackpad, ...).
int32_t     MTShimDeviceCount(void);
MTDeviceRef MTShimDeviceAt(int32_t index);
bool        MTShimDeviceIsBuiltIn(MTDeviceRef device);
/// Physical size of the touch surface in millimetres.
bool        MTShimDeviceSurfaceSizeMM(MTDeviceRef device, float *width, float *height);
bool        MTShimDeviceID(MTDeviceRef device, uint64_t *deviceID);

bool MTShimStart(MTDeviceRef device, MTShimFrameCallback callback);
void MTShimStop(MTDeviceRef device, MTShimFrameCallback callback);

/// The Taptic Engine under a Force Touch trackpad. The actuator is a retained CFTypeRef.
void   *MTShimActuatorCreate(uint64_t deviceID);
int32_t MTShimActuatorOpen(void *actuator);    // IOReturn, 0 = success
int32_t MTShimActuatorClose(void *actuator);
int32_t MTShimActuate(void *actuator, int32_t actuationID, uint32_t unknown1, float unknown2, float unknown3);
void    MTShimRelease(void *cfObject);

#endif
