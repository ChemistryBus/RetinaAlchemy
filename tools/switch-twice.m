// switch-twice: 同一进程内连续两次切档的诊断探针
// 用法: switch-twice <W1>x<H1> <W2>x<H2> [--permanent]
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

static CGDisplayModeRef findMode(CGDirectDisplayID d, size_t pw, size_t ph, double rr) {
    CFDictionaryRef opts = (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES
    };
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, opts);
    if (!modes) return NULL;
    CGDisplayModeRef found = NULL;
    for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) {
        CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        if ((size_t)CGDisplayModeGetPixelWidth(m) == pw &&
            (size_t)CGDisplayModeGetPixelHeight(m) == ph &&
            fabs(CGDisplayModeGetRefreshRate(m) - rr) < 0.5) {
            found = m;   // 返回后 modes 数组仍有效（借用），调用方立即使用
            break;
        }
    }
    return found;
}

static void report(const char *tag, CGDirectDisplayID d) {
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(d);
    printf("[%s] now: %zux%zu (%zux%zu px) @%.0fHz\n", tag,
           CGDisplayModeGetWidth(cur), CGDisplayModeGetHeight(cur),
           CGDisplayModeGetPixelWidth(cur), CGDisplayModeGetPixelHeight(cur),
           CGDisplayModeGetRefreshRate(cur));
    CFRelease(cur);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "Usage: switch-twice W1xH1 W2xH2 [--permanent]\n"); return 1; }
        BOOL permanent = (argc > 3 && strcmp(argv[3], "--permanent") == 0);

        CGDirectDisplayID displays[8]; uint32_t n = 0;
        CGGetActiveDisplayList(8, displays, &n);
        CGDirectDisplayID d = 0;
        for (uint32_t i = 0; i < n; i++) if (!CGDisplayIsBuiltin(displays[i])) { d = displays[i]; break; }
        if (!d) { fprintf(stderr, "no external display\n"); return 1; }

        size_t pw1, ph1, pw2, ph2;
        sscanf(argv[1], "%zux%zu", &pw1, &ph1);
        sscanf(argv[2], "%zux%zu", &pw2, &ph2);

        CGConfigureOption opt = permanent ? kCGConfigurePermanently : kCGConfigureForAppOnly;
        printf("== 同一进程两次切换 (%s) ==\n", permanent ? "PERMANENT" : "ForAppOnly");

        // 第一次
        CGDisplayModeRef m1 = findMode(d, pw1, ph1, 75);
        if (!m1) { fprintf(stderr, "mode1 not found\n"); return 1; }
        CGDisplayConfigRef cfg = NULL;
        CGBeginDisplayConfiguration(&cfg);
        CGConfigureDisplayWithDisplayMode(cfg, d, m1, NULL);
        CGError e1 = CGCompleteDisplayConfiguration(cfg, opt);
        printf("switch1 -> %s (err=0x%x)\n", argv[1], e1);
        report("after1", d);
        sleep(3);

        // 第二次（同进程！）
        CGDisplayModeRef m2 = findMode(d, pw2, ph2, 75);
        if (!m2) { fprintf(stderr, "mode2 not found\n"); return 1; }
        cfg = NULL;
        CGBeginDisplayConfiguration(&cfg);
        CGConfigureDisplayWithDisplayMode(cfg, d, m2, NULL);
        CGError e2 = CGCompleteDisplayConfiguration(cfg, opt);
        printf("switch2 -> %s (err=0x%x)\n", argv[2], e2);
        report("after2", d);
        sleep(3);

        report("final ", d);
    }
    return 0;
}
