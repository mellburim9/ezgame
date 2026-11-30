#include "CMultitouch.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stddef.h>

_Static_assert(sizeof(MTTouch) == 96, "MTTouch must match the framework's 96-byte contact record");

#define MT_PATH "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

typedef CFMutableArrayRef (*CreateListFn)(void);
typedef void    (*RegisterFn)(MTDeviceRef, MTShimFrameCallback);
typedef int32_t (*StartFn)(MTDeviceRef, int32_t);
typedef int32_t (*StopFn)(MTDeviceRef);
typedef bool    (*IsBuiltInFn)(MTDeviceRef);
typedef int32_t (*DimensionsFn)(MTDeviceRef, int32_t *, int32_t *);
typedef int32_t (*DeviceIDFn)(MTDeviceRef, uint64_t *);
typedef CFTypeRef (*ActuatorCreateFn)(uint64_t);
typedef int32_t (*ActuatorOpenCloseFn)(CFTypeRef);
typedef int32_t (*ActuateFn)(CFTypeRef, int32_t, uint32_t, float, float);

static struct {
    CreateListFn        createList;
    RegisterFn          registerCallback;
    RegisterFn          unregisterCallback;
    StartFn             start;
    StopFn              stop;
    IsBuiltInFn         isBuiltIn;
    DimensionsFn        dimensions;
    DeviceIDFn          deviceID;
    ActuatorCreateFn    actuatorCreate;
    ActuatorOpenCloseFn actuatorOpen;
    ActuatorOpenCloseFn actuatorClose;
    ActuateFn           actuate;
} fn;

static CFMutableArrayRef gDevices;
static bool gLoaded;

#define RESOLVE(field, name)                         \
    do {                                             \
        *(void **)(&fn.field) = dlsym(handle, name); \
        if (fn.field == NULL) return "missing symbol " name; \
    } while (0)

const char *MTShimLoad(void) {
    if (gLoaded) return NULL;
    void *handle = dlopen(MT_PATH, RTLD_NOW | RTLD_LOCAL);
    if (handle == NULL) return "could not open MultitouchSupport.framework";

    RESOLVE(createList,         "MTDeviceCreateList");
    RESOLVE(registerCallback,   "MTRegisterContactFrameCallback");
    RESOLVE(unregisterCallback, "MTUnregisterContactFrameCallback");
    RESOLVE(start,              "MTDeviceStart");
    RESOLVE(stop,               "MTDeviceStop");
    RESOLVE(isBuiltIn,          "MTDeviceIsBuiltIn");
    RESOLVE(dimensions,         "MTDeviceGetSensorSurfaceDimensions");
    RESOLVE(deviceID,           "MTDeviceGetDeviceID");
    RESOLVE(actuatorCreate,     "MTActuatorCreateFromDeviceID");
    RESOLVE(actuatorOpen,       "MTActuatorOpen");
    RESOLVE(actuatorClose,      "MTActuatorClose");
    RESOLVE(actuate,            "MTActuatorActuate");

    gDevices = fn.createList();
    gLoaded = true;
    return NULL;
}

int32_t MTShimDeviceCount(void) {
    return gDevices ? (int32_t)CFArrayGetCount(gDevices) : 0;
}

MTDeviceRef MTShimDeviceAt(int32_t index) {
    if (!gDevices || index < 0 || index >= CFArrayGetCount(gDevices)) return NULL;
    return (MTDeviceRef)CFArrayGetValueAtIndex(gDevices, index);
}

bool MTShimDeviceIsBuiltIn(MTDeviceRef device) {
    return gLoaded && device && fn.isBuiltIn(device);
}

bool MTShimDeviceSurfaceSizeMM(MTDeviceRef device, float *width, float *height) {
    if (!gLoaded || !device) return false;
    int32_t w = 0, h = 0;  // reported in hundredths of a millimetre
    if (fn.dimensions(device, &w, &h) != 0 || w <= 0 || h <= 0) return false;
    *width = (float)w / 100.0f;
    *height = (float)h / 100.0f;
    return true;
}

bool MTShimDeviceID(MTDeviceRef device, uint64_t *deviceID) {
    if (!gLoaded || !device) return false;
    return fn.deviceID(device, deviceID) == 0 && *deviceID != 0;
}

bool MTShimStart(MTDeviceRef device, MTShimFrameCallback callback) {
    if (!gLoaded || !device) return false;
    fn.registerCallback(device, callback);
    return fn.start(device, 0) == 0;
}

void MTShimStop(MTDeviceRef device, MTShimFrameCallback callback) {
    if (!gLoaded || !device) return;
    fn.unregisterCallback(device, callback);
    fn.stop(device);
}

void *MTShimActuatorCreate(uint64_t deviceID) {
    if (!gLoaded) return NULL;
    return (void *)fn.actuatorCreate(deviceID);
}

int32_t MTShimActuatorOpen(void *actuator) {
    return (gLoaded && actuator) ? fn.actuatorOpen((CFTypeRef)actuator) : -1;
}

int32_t MTShimActuatorClose(void *actuator) {
    return (gLoaded && actuator) ? fn.actuatorClose((CFTypeRef)actuator) : -1;
}

int32_t MTShimActuate(void *actuator, int32_t actuationID, uint32_t unknown1, float unknown2, float unknown3) {
    return (gLoaded && actuator) ? fn.actuate((CFTypeRef)actuator, actuationID, unknown1, unknown2, unknown3) : -1;
}

void MTShimRelease(void *cfObject) {
    if (cfObject) CFRelease((CFTypeRef)cfObject);
}
