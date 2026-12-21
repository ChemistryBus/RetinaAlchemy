// ra-bridge.m — ObjC 桥接实现（内存管理模式与 force-edid.m 同源）
#import "../app/Sources/CAVService/include/CAVService.h"
#import <Foundation/Foundation.h>

// 本文件按非 ARC 编译（swiftc 驱动的 clang 默认），CF 对象手动 CFRelease。

static BOOL ra_is_external(io_service_t service) {
    CFStringRef loc = IORegistryEntrySearchCFProperty(
        service, kIOServicePlane, CFSTR("Location"),
        kCFAllocatorDefault, kIORegistryIterateRecursively);
    if (!loc) return NO;
    NSString *location = (__bridge NSString *)loc;
    BOOL external = ![location isEqualToString:@"Embedded"];
    CFRelease(loc);
    return external;
}

// 解码 EDID 中的序列号（byte 12-15，小端）
static uint32_t ra_edid_serial(const uint8_t *edid) {
    return (uint32_t)edid[12] | ((uint32_t)edid[13] << 8)
         | ((uint32_t)edid[14] << 16) | ((uint32_t)edid[15] << 24);
}

int ra_read_edid_for_serial(uint8_t *out, size_t maxLen, uint32_t targetSerial) {
    @autoreleasepool {
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                         IOServiceMatching("DCPAVServiceProxy"),
                                         &iterator) != KERN_SUCCESS) return 0;
        int bytes = 0;
        io_service_t service;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL && bytes == 0) {
            if (ra_is_external(service)) {
                IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (av) {
                    CFDataRef edid = NULL;
                    if (IOAVServiceCopyEDID(av, &edid) == kIOReturnSuccess && edid) {
                        CFIndex len = CFDataGetLength(edid);
                        const uint8_t *p = CFDataGetBytePtr(edid);
                        if ((size_t)len <= maxLen && len >= 16 && ra_edid_serial(p) == targetSerial) {
                            memcpy(out, p, (size_t)len);
                            bytes = (int)len;
                        }
                        CFRelease(edid);
                    }
                    CFRelease(av);
                }
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return bytes;
    }
}

int ra_inject_edid_for_serial(const uint8_t *bytes, size_t length, uint32_t targetSerial) {
    @autoreleasepool {
        NSData *data = [NSData dataWithBytes:bytes length:length];
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                         IOServiceMatching("DCPAVServiceProxy"),
                                         &iterator) != KERN_SUCCESS) return 0;

        int ok = 0;
        io_service_t service;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
            BOOL external = ra_is_external(service);
            IOAVServiceRef av = NULL;
            if (external && targetSerial != 0) {
                // 读取该服务当前 EDID 的序列号，只有匹配目标才注入
                IOAVServiceRef probe = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (probe) {
                    CFDataRef cur = NULL;
                    uint32_t curSerial = 0;
                    if (IOAVServiceCopyEDID(probe, &cur) == kIOReturnSuccess && cur) {
                        CFIndex len = CFDataGetLength(cur);
                        if (len >= 16) curSerial = ra_edid_serial(CFDataGetBytePtr(cur));
                        CFRelease(cur);
                    }
                    CFRelease(probe);
                    if (curSerial != targetSerial) { IOObjectRelease(service); continue; }
                }
            }
            if (external) {
                av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (av) {
                    IOReturn r = IOAVServiceSetVirtualEDIDMode(av, 1, (__bridge CFDataRef)data);
                    if (r == kIOReturnSuccess) ok = 1;
                    CFRelease(av);
                }
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return ok;
    }
}

// ---- DDC/CI（VESA 标准）——协议与重试策略参考 MIT 开源 MonitorControl ----
#define RA_DDC_ADDRESS 0x37   // DisplayPort DDC 7 位地址
#define RA_DDC_DATA    0x51   // DDC/CI 数据地址

static uint8_t ra_ddc_checksum(uint8_t chk, uint8_t *data, int start, int end) {
    uint8_t result = chk;
    for (int i = start; i <= end; i++) result ^= data[i];
    return result;
}

static BOOL ra_ddc_perform(IOAVServiceRef av, uint8_t *send, int sendCount,
                           uint8_t *reply, int replyCount) {
    BOOL success = NO;
    uint8_t packet[32];
    int packetLen = 2 + sendCount + 1;
    packet[0] = (uint8_t)(0x80 | (sendCount + 1));
    packet[1] = (uint8_t)sendCount;
    memcpy(packet + 2, send, (size_t)sendCount);
    packet[packetLen - 1] = ra_ddc_checksum(
        sendCount == 1 ? RA_DDC_ADDRESS << 1 : (uint8_t)(RA_DDC_ADDRESS << 1 ^ RA_DDC_DATA),
        packet, 0, packetLen - 2);

    for (int attempt = 0; attempt < 5 && !success; attempt++) {
        for (int cycle = 0; cycle < 2 && !success; cycle++) {
            usleep(10000);
            success = IOAVServiceWriteI2C(av, RA_DDC_ADDRESS, RA_DDC_DATA,
                                          packet, (uint32_t)packetLen) == 0;
        }
        if (replyCount > 0) {
            usleep(50000);
            if (IOAVServiceReadI2C(av, RA_DDC_ADDRESS, 0, reply, (uint32_t)replyCount) == 0) {
                success = ra_ddc_checksum(0x50, reply, 0, replyCount - 2) == reply[replyCount - 1];
            }
        }
        if (!success) usleep(20000);
    }
    return success;
}

static IOAVServiceRef ra_av_service_for_serial(uint32_t serial) {
    io_iterator_t iterator;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                     IOServiceMatching("DCPAVServiceProxy"),
                                     &iterator) != KERN_SUCCESS) return NULL;
    IOAVServiceRef found = NULL;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL && !found) {
        if (ra_is_external(service)) {
            IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
            if (av) {
                CFDataRef cur = NULL;
                if (IOAVServiceCopyEDID(av, &cur) == kIOReturnSuccess && cur) {
                    CFIndex len = CFDataGetLength(cur);
                    if (len >= 16 && ra_edid_serial(CFDataGetBytePtr(cur)) == serial)
                        found = av;   // 所有权转移给调用方
                    CFRelease(cur);
                }
                if (!found) CFRelease(av);
            }
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return found;
}

int ra_ddc_read_brightness_for_serial(uint32_t serial,
                                      unsigned *current, unsigned *max) {
    @autoreleasepool {
        IOAVServiceRef av = ra_av_service_for_serial(serial);
        if (!av) return 0;
        uint8_t send[1] = { 0x10 };            // VCP 亮度指令
        uint8_t reply[11] = { 0 };
        BOOL ok = ra_ddc_perform(av, send, 1, reply, 11);
        CFRelease(av);
        if (!ok) return 0;
        *max = (unsigned)reply[6] * 256 + reply[7];
        *current = (unsigned)reply[8] * 256 + reply[9];
        return 1;
    }
}

int ra_ddc_write_brightness_for_serial(uint32_t serial, unsigned percent) {
    @autoreleasepool {
        if (percent > 100) percent = 100;
        unsigned current = 0, max = 0;
        if (!ra_ddc_read_brightness_for_serial(serial, &current, &max) || max == 0)
            return 0;
        unsigned raw = (unsigned)((double)max * percent / 100.0 + 0.5);
        IOAVServiceRef av = ra_av_service_for_serial(serial);
        if (!av) return 0;
        uint8_t send[3] = { 0x10, (uint8_t)(raw >> 8), (uint8_t)(raw & 0xFF) };
        BOOL ok = ra_ddc_perform(av, send, 3, NULL, 0);
        CFRelease(av);
        return ok ? 1 : 0;
    }
}

// ---- 系统记录的显示器属性（IOKit：IOMobileFramebufferShim 的 DisplayAttributes）----
// NativeFormatHorizontal/VerticalPixels = 显示器的原生像素格式。部分显示器（尤其
// 高刷/高带宽屏，如三星 G70D、P275MV MAX）的 EDID 首选时序在 macOS 里是乱码，
// 而这里仍是可信的真值；个别屏会报成"能收的最大信号"而非面板原生，所以只作候选之一。
// 按序列号匹配（serial = 0 时取序列号为 0 的那一台）。返回 1 = 找到。
int ra_native_format_pixels(uint32_t serial, int *width, int *height) {
    @autoreleasepool {
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                         IOServiceMatching("IOMobileFramebufferShim"),
                                         &iterator) != KERN_SUCCESS) return 0;
        int found = 0;
        io_service_t service;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL && !found) {
            CFTypeRef attrs = IORegistryEntryCreateCFProperty(service, CFSTR("DisplayAttributes"),
                                                              kCFAllocatorDefault, 0);
            if (attrs) {
                NSDictionary *dict = [(__bridge NSDictionary *)attrs objectForKey:@"ProductAttributes"];
                NSNumber *sn = [dict objectForKey:@"SerialNumber"];
                NSNumber *w = [(__bridge NSDictionary *)attrs objectForKey:@"NativeFormatHorizontalPixels"];
                NSNumber *h = [(__bridge NSDictionary *)attrs objectForKey:@"NativeFormatVerticalPixels"];
                if (sn && w && h && (uint32_t)sn.unsignedIntValue == serial) {
                    *width = w.intValue; *height = h.intValue; found = 1;
                }
                CFRelease(attrs);
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return found;
    }
}

int ra_inject_edid(const uint8_t *bytes, size_t length) {
    return ra_inject_edid_mode(bytes, length, 1);
}

int ra_inject_edid_mode(const uint8_t *bytes, size_t length, uint32_t mode) {
    @autoreleasepool {
        NSData *data = [NSData dataWithBytes:bytes length:length];
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                         IOServiceMatching("DCPAVServiceProxy"),
                                         &iterator) != KERN_SUCCESS) return 0;

        int ok = 0;
        io_service_t service;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
            BOOL external = ra_is_external(service);
            IOAVServiceRef av = NULL;
            if (external) {
                av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (av) {
                    IOReturn r = IOAVServiceSetVirtualEDIDMode(av, mode, (__bridge CFDataRef)data);
                    if (r == kIOReturnSuccess) ok = 1;
                    CFRelease(av);
                }
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return ok;
    }
}

int ra_reset_edid(void) {
    @autoreleasepool {
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                         IOServiceMatching("DCPAVServiceProxy"),
                                         &iterator) != KERN_SUCCESS) return 0;

        int ok = 0;
        io_service_t service;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
            BOOL external = ra_is_external(service);
            IOAVServiceRef av = NULL;
            if (external) {
                av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (av) {
                    IOReturn r = IOAVServiceSetVirtualEDIDMode(av, 0, NULL);
                    if (r == kIOReturnSuccess) ok = 1;
                    CFRelease(av);
                }
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return ok;
    }
}

int ra_read_edid(uint8_t *out, size_t maxLen) {
    @autoreleasepool {
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                         IOServiceMatching("DCPAVServiceProxy"),
                                         &iterator) != KERN_SUCCESS) return 0;

        int bytes = 0;
        io_service_t service;
        while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL && bytes == 0) {
            if (ra_is_external(service)) {
                IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (av) {
                    CFDataRef edid = NULL;
                    if (IOAVServiceCopyEDID(av, &edid) == kIOReturnSuccess && edid) {
                        CFIndex len = CFDataGetLength(edid);
                        if ((size_t)len <= maxLen) {
                            memcpy(out, CFDataGetBytePtr(edid), (size_t)len);
                            bytes = (int)len;
                        }
                        CFRelease(edid);
                    }
                    CFRelease(av);
                }
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
        return bytes;
    }
}
