// set-mode: switch an external display to a specific mode via PUBLIC CoreGraphics API.
// Unlike force-edid (which unlocks HiDPI modes via virtual EDID), this tool only
// switches among the modes macOS currently offers. Run force-edid first if the
// HiDPI modes are not yet unlocked.
//
// Usage:
//   set-mode list                 List modes of the external display
//   set-mode <W>x<H>[@Hz]         Switch to HiDPI mode whose UI size is W x H
//                                 e.g. set-mode 1280x800@75
//   set-mode native[@Hz]          Switch to the 1x native (non-HiDPI) mode
//   set-mode --permanent          Apply persistently (default: temporary,
//                                 reverts on reboot / replug / sleep-wake)
//
// All changes are reversible: re-run with another mode, or reboot, or use
// System Settings > Displays.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// HiDPI test: pixel size differs from point (UI) size.
// (CGDisplayModeIsHiDPI is documented but not exported by CoreGraphics,
//  so we use the pixel != point definition, same as list-modes.)
static BOOL isHiDPI(CGDisplayModeRef m) {
    return (CGDisplayModeGetPixelWidth(m) != CGDisplayModeGetWidth(m)) ||
           (CGDisplayModeGetPixelHeight(m) != CGDisplayModeGetHeight(m));
}

static BOOL g_permanent = NO;

static void usage(void) {
    fprintf(stderr,
        "Usage: set-mode list\n"
        "       set-mode <W>x<H>[@Hz]    (HiDPI mode by UI size, e.g. 1280x800@75)\n"
        "       set-mode 1x<W>x<H>[@Hz]  (explicit 1x non-HiDPI mode)\n"
        "       set-mode native[@Hz]     (1x native mode = largest 1x)\n"
        "       Options: --permanent\n");
}

// Find a non-builtin active display; with targetSerial != 0, match by serial.
static CGDirectDisplayID findExternalDisplay(uint32_t targetSerial) {
    CGDirectDisplayID displays[16];
    uint32_t count = 0;
    if (CGGetActiveDisplayList(16, displays, &count) != kCGErrorSuccess) return 0;
    for (uint32_t i = 0; i < count; i++) {
        if (CGDisplayIsBuiltin(displays[i])) continue;
        if (targetSerial != 0 && CGDisplaySerialNumber(displays[i]) != targetSerial) continue;
        return displays[i];
    }
    return 0;
}

static void printMode(const char *tag, CGDisplayModeRef m) {
    if (!m) { printf("%s (null)\n", tag); return; }
    printf("%s %zux%zu (%zux%zu px) @ %.2fHz%s\n",
           tag,
           CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m),
           CGDisplayModeGetPixelWidth(m), CGDisplayModeGetPixelHeight(m),
           CGDisplayModeGetRefreshRate(m),
           isHiDPI(m) ? "  [HiDPI]" : "");
}

// Pick the best HiDPI mode whose UI (point) size is w x h; NULL if none.
// If refresh > 0, only modes within 0.5 Hz of it; otherwise the highest refresh.
static CGDisplayModeRef pickHiDPIMode(CGDirectDisplayID d,
                                      size_t w, size_t h, double refresh) {
    CFDictionaryRef opts = (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES
    };
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, opts);
    if (!modes) return NULL;

    CGDisplayModeRef best = NULL;
    double bestRefresh = -1;
    for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) {
        CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        size_t pw = CGDisplayModeGetPixelWidth(m), ph = CGDisplayModeGetPixelHeight(m);
        size_t mw = CGDisplayModeGetWidth(m), mh = CGDisplayModeGetHeight(m);
        BOOL hidpi = (pw != mw) || (ph != mh) || isHiDPI(m);

        if (!hidpi || mw != w || mh != h) continue;

        double rr = CGDisplayModeGetRefreshRate(m);
        if (refresh > 0 && fabs(rr - refresh) >= 0.5) continue;
        if (!best || rr > bestRefresh) { best = m; bestRefresh = rr; }
    }
    CFRelease(modes);
    return best;
}

// Pick a 1x (non-HiDPI) mode. Without wantW/wantH: the largest pixel area
// (the panel's own resolution). With them: that exact 1x size.
static CGDisplayModeRef pickNativeMode(CGDirectDisplayID d, double refresh,
                                       size_t wantW, size_t wantH) {
    CFDictionaryRef opts = (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES
    };
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, opts);
    if (!modes) return NULL;

    CGDisplayModeRef best = NULL;
    double bestRefresh = -1;
    uint64_t bestArea = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) {
        CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        size_t pw = CGDisplayModeGetPixelWidth(m), ph = CGDisplayModeGetPixelHeight(m);
        size_t mw = CGDisplayModeGetWidth(m), mh = CGDisplayModeGetHeight(m);
        BOOL hidpi = (pw != mw) || (ph != mh) || isHiDPI(m);
        if (hidpi) continue;
        if (wantW && (pw != wantW || ph != wantH)) continue;

        double rr = CGDisplayModeGetRefreshRate(m);
        if (refresh > 0 && fabs(rr - refresh) >= 0.5) continue;

        uint64_t area = (uint64_t)pw * ph;
        if (!best || area > bestArea || (area == bestArea && rr > bestRefresh)) {
            best = m; bestArea = area; bestRefresh = rr;
        }
    }
    CFRelease(modes);
    return best;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { usage(); return 1; }

        // Parse args
        const char *spec = NULL;
        BOOL wantList = NO;
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--permanent") == 0) g_permanent = YES;
            else if (strcmp(argv[i], "list") == 0) wantList = YES;
            else spec = argv[i];
        }

        // 可选 --serial <n> 定点操作某台屏（多屏安全）
        uint32_t targetSerial = 0;
        for (int i = 1; i < argc; i++) {
            if (strncmp(argv[i], "--serial", 8) == 0) {
                const char *v = (argv[i][8] == '=') ? argv[i] + 9 : (i + 1 < argc ? argv[++i] : NULL);
                if (v) targetSerial = (uint32_t)strtoul(v, NULL, 10);
            }
        }
        CGDirectDisplayID d = findExternalDisplay(targetSerial);
        if (!d) { fprintf(stderr, "Error: no matching external display found.\n"); return 1; }

        CGDisplayModeRef current = CGDisplayCopyDisplayMode(d);
        printf("External display ID=%u\n", d);
        printMode("  current:", current);

        if (wantList) {
            CFDictionaryRef opts = (__bridge CFDictionaryRef)@{
                (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES
            };
            CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, opts);
            if (modes) {
                printf("  available modes:\n");
                for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) {
                    CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
                    size_t pw = CGDisplayModeGetPixelWidth(m), ph = CGDisplayModeGetPixelHeight(m);
                    size_t mw = CGDisplayModeGetWidth(m), mh = CGDisplayModeGetHeight(m);
                    BOOL hidpi = (pw != mw) || (ph != mh) || isHiDPI(m);
                    if (hidpi || (current && CFEqual(m, current)))
                        printMode("    ", m);
                }
                CFRelease(modes);
            }
            if (current) CFRelease(current);
            return 0;
        }

        if (!spec) { usage(); if (current) CFRelease(current); return 1; }

        // Parse "[native|WxH][@Hz]"
        size_t w = 0, h = 0; double refresh = 0;
        const char *at = strchr(spec, '@');
        char sizePart[64] = {0};
        if (at) {
            size_t n = (size_t)(at - spec);
            if (n >= sizeof(sizePart)) n = sizeof(sizePart) - 1;
            memcpy(sizePart, spec, n);
            refresh = atof(at + 1);
        } else {
            snprintf(sizePart, sizeof(sizePart), "%s", spec);
        }

        CGDisplayModeRef target = NULL;
        if (strcmp(sizePart, "native") == 0) {
            target = pickNativeMode(d, refresh, 0, 0);
        } else if (strncmp(sizePart, "1x", 2) == 0) {
            // "1xWxH[@Hz]"：显式选择 1x（非 HiDPI）档
            if (sscanf(sizePart + 2, "%zux%zu", &w, &h) != 2 || w == 0 || h == 0) {
                fprintf(stderr, "Error: cannot parse \"%s\" (expected 1xWxH[@Hz])\n", spec);
                if (current) CFRelease(current);
                return 1;
            }
            target = pickNativeMode(d, refresh, w, h);
        } else {
            if (sscanf(sizePart, "%zux%zu", &w, &h) != 2 || w == 0 || h == 0) {
                fprintf(stderr, "Error: cannot parse \"%s\" (expected native | 1xWxH | WxH[@Hz])\n", spec);
                if (current) CFRelease(current);
                return 1;
            }
            target = pickHiDPIMode(d, w, h, refresh);
        }
        if (!target) {
            fprintf(stderr, "Error: no matching %s mode found for \"%s\".\n"
                    "  Run `set-mode list` to see available modes.\n",
                    strcmp(sizePart, "native") == 0 ? "native" : "HiDPI", spec);
            if (current) CFRelease(current);
            return 1;
        }

        printf("  switching to:\n");
        printMode("  target: ", target);
        printf("  persistence: %s\n", g_permanent ? "permanent (saved in prefs)" : "temporary (reverts on reboot/replug/sleep)");

        CGDisplayConfigRef config = NULL;
        CGError err = CGBeginDisplayConfiguration(&config);
        if (err == kCGErrorSuccess) {
            CGConfigureDisplayWithDisplayMode(config, d, target, NULL);
            err = CGCompleteDisplayConfiguration(config,
                    g_permanent ? kCGConfigurePermanently : kCGConfigureForAppOnly);
        }
        if (err != kCGErrorSuccess) {
            fprintf(stderr, "Error: CGCompleteDisplayConfiguration failed (0x%x)\n", err);
            if (current) CFRelease(current);
            return 1;
        }

        CGDisplayModeRef now = CGDisplayCopyDisplayMode(d);
        printf("  now:     ");
        printMode("", now);
        if (now) CFRelease(now);
        printf("\nDone. To revert: `set-mode native@75` (or reboot, or System Settings > Displays).\n");

        if (target) CFRelease(target);
        if (current) CFRelease(current);
        return 0;
    }
}
