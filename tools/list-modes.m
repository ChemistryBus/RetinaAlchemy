// list-modes: enumerate all display modes per display via public CoreGraphics API
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        CGDirectDisplayID displays[16];
        uint32_t count = 0;
        CGGetActiveDisplayList(16, displays, &count);
        for (uint32_t i = 0; i < count; i++) {
            CGDirectDisplayID d = displays[i];
            BOOL builtin = CGDisplayIsBuiltin(d);
            uint32_t w = (uint32_t)CGDisplayPixelsWide(d);
            uint32_t h = (uint32_t)CGDisplayPixelsHigh(d);
            printf("Display %u  %ux%u  %s  ID=%u\n", i, w, h, builtin ? "[built-in]" : "[external]", d);

            CGDisplayModeRef current = CGDisplayCopyDisplayMode(d);
            CFDictionaryRef opts = (__bridge CFDictionaryRef)@{
                (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES
            };
            CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, opts);
            if (!modes) { printf("  (no modes)\n"); continue; }
            CFIndex n = CFArrayGetCount(modes);
            CFIndex hidpiCount = 0;
            for (CFIndex j = 0; j < n; j++) {
                CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, j);
                size_t pw = CGDisplayModeGetPixelWidth(m), ph = CGDisplayModeGetPixelHeight(m);
                size_t w = CGDisplayModeGetWidth(m), h = CGDisplayModeGetHeight(m);
                BOOL hidpi = (pw != w) || (ph != h);
                if (hidpi) hidpiCount++;
                BOOL isCur = current && CFEqual(m, current);
                if (isCur || hidpi) {   // show current modes + all HiDPI modes
                    printf("  %s%s %zux%zu (%zux%zu px) @ %.2fHz%s\n",
                           isCur ? "*" : " ",
                           hidpi ? " HiDPI" : "      ",
                           w, h, pw, ph,
                           CGDisplayModeGetRefreshRate(m),
                           isCur ? "  <-- CURRENT" : "");
                }
            }
            printf("  total modes: %ld, HiDPI modes: %ld\n", (long)n, (long)hidpiCount);
            if (current) CFRelease(current);
            CFRelease(modes);
        }
    }
    return 0;
}
