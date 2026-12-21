#ifndef CAVSERVICE_H
#define CAVSERVICE_H

#import <CoreFoundation/CoreFoundation.h>
#import <IOKit/IOKitLib.h>

// ============ IOAVService 系列：Apple Silicon 显示协商（DCP）的用户态接口 ============
// 未公开文档化，但符号长期存在于 IOKit.framework 中，自 macOS 10.15 起
// 被社区（公开 gist / 开源项目）广泛验证。本声明仅引用，不做任何逆向。
typedef CFTypeRef IOAVServiceRef;

// 由 DCPAVServiceProxy io_service 创建 AV 服务句柄（用后需 CFRelease）
IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);

// 读取该显示服务当前的 EDID
IOReturn IOAVServiceCopyEDID(IOAVServiceRef service, CFDataRef *edidData);

// 设置"虚拟 EDID"：mode=1 注入 edidData（显示器自身的原始 EDID），
// mode=0 还原。注入后 macOS 即按高分屏对待该显示器。
IOReturn IOAVServiceSetVirtualEDIDMode(IOAVServiceRef service, uint32_t mode, CFDataRef edidData);

// ============ RetinaAlchemy ObjC 桥接层（ra-bridge.m 实现） ============
// 注入/还原/读取的内存管理经真机验证（与 tools/force-edid.m 同源），
// Swift 侧一律调用这些函数，避免 Swift/CF 桥接的边界行为差异。

// 对所有外接显示器注入 EDID 字节流。返回 1 = 成功，0 = 失败。
int ra_inject_edid(const uint8_t *bytes, size_t length);

// 【多屏正确性】定点注入：只注入到"当前 EDID 序列号 == targetSerial"的
// 显示服务（每个服务的当前 EDID 反映其注入状态，健康时即各自物理身份）。
// 返回 1 = 至少一个服务注入成功；serial 传 0 = 退化为全体注入。
int ra_inject_edid_for_serial(const uint8_t *bytes, size_t length, uint32_t targetSerial);

// 读取"当前 EDID 序列号 == targetSerial"的显示服务的 EDID。返回字节数，0 = 未找到。
int ra_read_edid_for_serial(uint8_t *out, size_t maxLen, uint32_t targetSerial);

// ============ DDC/CI（VESA 标准）经 IOAVService I2C 通道 ============
// 协议实现参考 MIT 协议开源项目 MonitorControl 的公开源码与 VESA DDC/CI 标准。
// 外接屏亮度（VCP 指令 0x10）经此通道读写。
IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t address,
                             uint32_t dataAddress, uint8_t *data, uint32_t length);
IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t address,
                            uint32_t dataAddress, uint8_t *data, uint32_t length);

// 定点亮度读写（按序列号匹配显示服务）。read 返回 1 = 成功；
// write 的 value 为 0–100 的百分比（内部映射到 VCP 原始值）。
int ra_ddc_read_brightness_for_serial(uint32_t serial,
                                      unsigned *current, unsigned *max);
int ra_ddc_write_brightness_for_serial(uint32_t serial, unsigned percent);

// 同上，但显式指定 IOAVServiceSetVirtualEDIDMode 的 mode 参数（实验用）
int ra_inject_edid_mode(const uint8_t *bytes, size_t length, uint32_t mode);

// 对所有外接显示器还原原始身份（撤销虚拟 EDID）。返回 1 = 成功。
int ra_reset_edid(void);

// 读取系统记录的显示器原生像素格式（按序列号匹配；0 = 取序列号为 0 的那台）。
// 返回 1 = 找到。
int ra_native_format_pixels(uint32_t serial, int *width, int *height);

// 读取第一个外接显示器的当前 EDID 到 out（容量 maxLen）。返回实际字节数，0 = 失败。
int ra_read_edid(uint8_t *out, size_t maxLen);

// ============ 特权助手（v0.5）============
// 背景：修改过首选时序的 EDID（用于生成系统本来没有的档位）只有 root 身份
// 注入才会被 DCP 采纳，用户态注入被无视——这就是 SwitchResX 能做而我们
// 此前做不到的唯一差别。助手 = 由 SMAppService 注册的 LaunchDaemon，
// 不常驻（只在被调用时由系统唤起），只做一件事：代为注入/还原 EDID。
#define RA_HELPER_SERVICE_NAME "com.chemistrybus.retinaalchemy.helper"

typedef void (^RAIntReply)(int32_t result);
typedef void (^RAStringReply)(NSString *version);

// 助手与 App/代理之间的 XPC 协议（按需唤起，无需常驻）
@protocol RAHelperProtocol
- (void)pingWithReply:(RAStringReply)reply;
// 定点注入：只动"当前 EDID 序列号 == serial"的显示服务。result：1 成功 / 0 失败 /
// -1 请求被拒绝（调用方校验未过或 EDID 不合法）
- (void)injectEDID:(NSData *)edid serial:(uint32_t)serial reply:(RAIntReply)reply;
// 还原所有外接显示器的原始身份
- (void)resetWithReply:(RAIntReply)reply;
@end

#endif /* CAVSERVICE_H */
