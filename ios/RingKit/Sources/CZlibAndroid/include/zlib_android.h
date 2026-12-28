// zlib C API for Android builds, using the Android NDK sysroot header and libz.
// Apple platforms import zlib; Linux imports CZlib (pkgConfig: zlib).
#if defined(__ANDROID__)
#include <zlib.h>
#endif
