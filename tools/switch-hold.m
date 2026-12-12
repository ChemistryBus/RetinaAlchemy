// switch-hold: 验证"用解锁时缓存的模式引用，从缩放档位切回原生 2x 档"
// 流程：在原生 2x 状态捕获 3840x2400 引用 → 切到 2560x1600 → 等 3 秒
//      （确认 3840 从枚举表消失）→ 用缓存引用切回 → 报告结果
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

static CGDirectDisplayID externalDisplay(void) {
    CGDirectDisplayID ds[8]; uint32_t n = 0;
    CGGetActiveDisplayList(8, ds, &n);
    for (uint32_t i = 0; i < n; i++) if (!CGDisplayIsBuiltin(ds[i])) return ds[i];
    return 0;
}

static void report(const char *tag, CGDirectDisplayID d) {
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(d);
    printf("[%s] now: %zux%zu (%zux%zu px) @%.0fHz\n", tag,
           CGDisplayModeGetWidth(cur), CGDisplayModeGetHeight(cur),
           CGDisplayModeGetPixelWidth(cur), CGDisplayModeGetPixelHeight(cur),
           CGDisplayModeGetRefreshRate(cur));
    CFRelease(cur);
}

static CGDisplayModeRef findByPixel(CGDirectDisplayID d, size_t pw, size_t ph, double rr) {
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
            fabs(CGDisplayModeGetRefreshRate(m) - rr) < 0.5) { found = m; break; }
    }
    return found;
}

int main(void) {
    @autoreleasepool {
        CGDirectDisplayID d = externalDisplay();
        if (!d) { fprintf(stderr, "no external display\n"); return 1; }

        // 1. 原生状态捕获 3840x2400 引用（并保留它！）
        CGDisplayModeRef held = findByPixel(d, 3840, 2400, 75);
        if (!held) { fprintf(stderr, "3840x2400 not found at start\n"); return 1; }
        CFRetain(held);
        report("start ", d);

        // 2. 切到 2560x1600
        CGDisplayModeRef scaled = findByPixel(d, 2560, 1600, 75);
        if (!scaled) { fprintf(stderr, "2560x1600 not found\n"); CFRelease(held); return 1; }
        CGDisplayConfigRef cfg = NULL;
        CGBeginDisplayConfiguration(&cfg);
        CGConfigureDisplayWithDisplayMode(cfg, d, scaled, NULL);
        CGError e1 = CGCompleteDisplayConfiguration(cfg, kCGConfigureForAppOnly);
        printf("switch away -> err=0x%x\n", e1);
        sleep(3);

        // 3. 确认枚举表里 3840 已消失
        CGDisplayModeRef gone = findByPixel(d, 3840, 2400, 75);
        printf("enumeration at scaled state: 3840x2400 %s\n", gone ? "STILL LISTED" : "GONE (confirmed)");
        if (gone) CFRelease(gone);

        // 4. 用缓存引用切回
        cfg = NULL;
        CGBeginDisplayConfiguration(&cfg);
        CGConfigureDisplayWithDisplayMode(cfg, d, held, NULL);
        CGError e2 = CGCompleteDisplayConfiguration(cfg, kCGConfigureForAppOnly);
        printf("switch back with HELD ref -> err=0x%x\n", e2);
        sleep(2);
        report("final ", d);
        printf("==> %s\n",
            CGDisplayModeGetPixelWidth(CGDisplayCopyDisplayMode(d)) == 3840
                ? "缓存引用切回成功 ✅" : "缓存引用切回失败 ❌");
        CFRelease(held);
    }
    return 0;
}
