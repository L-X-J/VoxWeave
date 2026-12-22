#import "include/OfflineAsrOrtApplePlugin.h"

// OrtApiBase is an opaque pointer at this boundary. Keeping the only native
// reference here ensures the archive object is linked for Dart FFI on iOS.
typedef struct OrtApiBase OrtApiBase;
extern const OrtApiBase *OrtGetApiBase(void);

__attribute__((visibility("default"), used, noinline))
const OrtApiBase *OfflineAsrOrtGetApiBase(void) {
  return OrtGetApiBase();
}

@implementation OfflineAsrOrtApplePlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  (void)registrar;
  (void)OfflineAsrOrtGetApiBase();
}

@end
