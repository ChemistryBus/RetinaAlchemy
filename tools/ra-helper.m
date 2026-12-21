// ra-helper.m — 特权助手（root LaunchDaemon，按需唤起，不常驻）
//
// 为什么要它：修改过首选时序的 EDID 只有 root 注入才被 DCP 采纳（用户态被
// 无视）。助手只做一件事——代 App/代理注入/还原 EDID；注入实现复用
// ra-bridge.m（与 CLI 工具同源，久经真机验证）。
//
// 安装：App 经管理员授权脚本把本程序复制到 /Library/PrivilegedHelperTools/，
// 登记 LaunchDaemon，并写一份 root 持有的调用方白名单（路径 + 签名哈希）。
//
// 安全边界（三道闸，全部自研）：
// 1. 调用方校验：只接受白名单里的程序（主程序与后台代理），且其实时签名
//    哈希必须与白名单一致（被替换/篡改即拒绝）。
// 2. 请求校验：EDID 必须格式合法、基础块校验和正确、身份字段里的序列号
//    与目标显示器一致——助手不能被当成通用的"任意 EDID 注入器"。
// 3. 定点注入：只动目标显示器，绝不波及其他屏。
//
// 本文件与 ra-bridge.m 同为非 ARC 编译（Makefile 里 clang 不带 -fobjc-arc），
// CF/NS 对象手动管理。

#import "../app/Sources/CAVService/include/CAVService.h"
#import <Foundation/Foundation.h>
#import <Security/Security.h>

static NSString *const RAHelperVersion = @"1";

// 助手的运行日志（root 身份写 /Library/Logs，排查"为什么被拒"时看这里）。
// NSLog 在 LaunchDaemon 里不进统一日志，所以自己落文件；只记事件不记隐私。
static void ra_log(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSString *stamp = [[[NSDate date] description] substringToIndex:19];
    NSString *entry = [NSString stringWithFormat:@"%@ %@\n", stamp, line];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:@"/Library/Logs/RetinaAlchemyHelper.log"];
    if (!fh) {
        [entry writeToFile:@"/Library/Logs/RetinaAlchemyHelper.log" atomically:YES
                 encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    [fh seekToEndOfFile];
    [fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}

// 白名单：安装时写入、root 持有。每行"程序路径 签名哈希"。
// App 更新/重新签名后哈希会变 → 重装助手即更新白名单。
#define RA_ALLOWED_CLIENTS "/Library/Application Support/RetinaAlchemy/allowed-clients"

// 闸 1：调用方必须是白名单里的程序，且磁盘上的它此刻的签名哈希与白名单一致
//（程序被替换/篡改后哈希对不上，立即失去资格）
static BOOL ra_client_allowed(NSXPCConnection *connection) {
    pid_t pid = connection.processIdentifier;
    if (pid <= 0) return NO;

    NSString *allowed = [NSString stringWithContentsOfFile:@RA_ALLOWED_CLIENTS
                                                  encoding:NSUTF8StringEncoding error:NULL];
    if (allowed.length == 0) {
        ra_log(@"拒绝：白名单不存在或为空");
        return NO;
    }

    SecCodeRef code = NULL;
    NSDictionary *attrs = @{(__bridge id)kSecGuestAttributePid : @(pid)};
    if (SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attrs,
                                       kSecCSDefaultFlags, &code) != errSecSuccess) {
        return NO;
    }
    BOOL result = NO;
    SecStaticCodeRef staticCode = NULL;
    if (SecCodeCopyStaticCode(code, kSecCSDefaultFlags, &staticCode) == errSecSuccess) {
        CFDictionaryRef info = NULL;
        if (SecCodeCopySigningInformation(staticCode, kSecCSDefaultFlags, &info) == errSecSuccess) {
            NSDictionary *dict = (__bridge NSDictionary *)info;
            // 系统返回的是 NSURL；兼容个别版本给 NSString 的情况
            id mainExecutable = [dict objectForKey:(__bridge id)kSecCodeInfoMainExecutable];
            NSString *clientPath = [([mainExecutable isKindOfClass:[NSURL class]]
                                     ? [(NSURL *)mainExecutable path] : [mainExecutable description])
                                    stringByResolvingSymlinksInPath];
            // 本机 SDK 头文件未导出 kSecCodeInfoCDHash，按其固定键名取（值即 "cdhash"）
            // 签名指纹：新版系统给的是"指纹表"（cdhashes 数组 + cdhashes-full 字典，
            // 含 SHA-1 与 SHA-256 等多种算法），旧版的单值 cdhash 键已不存在。
            // 这里把调用方的全部指纹收进集合，再与白名单逐一比对。
            NSMutableSet *clientHashes = [NSMutableSet set];
            void (^addHash)(id) = ^(id value) {
                if (![value isKindOfClass:[NSData class]]) return;
                NSData *data = value;
                const uint8_t *bytes = data.bytes;
                NSMutableString *hex = [NSMutableString string];
                for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02x", bytes[i]];
                if (hex.length) [clientHashes addObject:hex];
            };
            id hashes = [dict objectForKey:(__bridge id)CFSTR("cdhashes")];
            if ([hashes isKindOfClass:[NSArray class]]) {
                for (id value in (NSArray *)hashes) addHash(value);
            }
            id hashesFull = [dict objectForKey:(__bridge id)CFSTR("cdhashes-full")];
            if ([hashesFull isKindOfClass:[NSDictionary class]]) {
                for (id value in [(NSDictionary *)hashesFull allValues]) addHash(value);
            }
            addHash([dict objectForKey:(__bridge id)CFSTR("cdhash")]);   // 旧系统的单值形式
            ra_log(@"校验调用方 pid=%d 路径=%@", pid, clientPath);
            for (NSString *line in [allowed componentsSeparatedByString:@"\n"]) {
                NSArray *parts = [[line componentsSeparatedByCharactersInSet:
                                   [NSCharacterSet whitespaceCharacterSet]]
                                  filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
                // 每行：程序路径 后接一个或多个指纹
                if (parts.count >= 2 && [parts[0] isEqualToString:clientPath]) {
                    for (NSUInteger i = 1; i < parts.count; i++) {
                        if ([clientHashes containsObject:parts[i]]) { result = YES; break; }
                    }
                }
                if (result) break;
            }
            CFRelease(info);
        }
        CFRelease(staticCode);
    }
    CFRelease(code);
    if (!result) ra_log(@"拒绝：pid=%d 不在白名单或签名不符", pid);
    return result;
}

// 闸 2：EDID 格式与身份校验
static BOOL ra_edid_is_valid(NSData *data, uint32_t serial) {
    if (![data isKindOfClass:[NSData class]]) return NO;
    const uint8_t *p = data.bytes;
    NSUInteger n = data.length;
    static const uint8_t header[8] = {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    if (n < 128 || n > 512 || n % 128 != 0 || memcmp(p, header, 8) != 0) return NO;
    if (serial == 0) return NO;
    uint32_t edidSerial = (uint32_t)p[12] | ((uint32_t)p[13] << 8)
                        | ((uint32_t)p[14] << 16) | ((uint32_t)p[15] << 24);
    if (edidSerial != serial) return NO;
    int sum = 0;
    for (int i = 0; i < 127; i++) sum += p[i];
    return ((sum + p[127]) & 0xFF) == 0;   // 基础块校验和
}

@interface RAHelperService : NSObject <RAHelperProtocol>
@property (nonatomic, retain) NSXPCConnection *connection;
@end

@implementation RAHelperService
@synthesize connection = _connection;

- (void)pingWithReply:(RAStringReply)reply {
    // 应答里带上自己的身份，调用方（和验收脚本）据此核对"确实是 root 在办事"
    reply([NSString stringWithFormat:@"%@ uid=%d", RAHelperVersion, getuid()]);
}

- (void)injectEDID:(NSData *)edid serial:(uint32_t)serial reply:(RAIntReply)reply {
    if (!ra_client_allowed(self.connection)) { reply(-1); return; }
    if (!ra_edid_is_valid(edid, serial)) { ra_log(@"拒绝：EDID 不合法"); reply(-1); return; }
    int ok = ra_inject_edid_for_serial(edid.bytes, edid.length, serial);
    ra_log(@"定点注入 serial=%u 长度=%lu → %d", serial, (unsigned long)edid.length, ok);
    reply((int32_t)ok);
}

- (void)resetWithReply:(RAIntReply)reply {
    if (!ra_client_allowed(self.connection)) { reply(-1); return; }
    int ok = ra_reset_edid();
    NSLog(@"[RetinaAlchemyHelper] 还原 → %d", ok);
    reply((int32_t)ok);
}
@end

// 保持已接受的连接不被释放
static NSMutableArray *g_connections;

@interface RAHelperListener : NSObject <NSXPCListenerDelegate>
@end

@implementation RAHelperListener
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    RAHelperService *service = [[[RAHelperService alloc] init] autorelease];
    service.connection = connection;
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(RAHelperProtocol)];
    connection.exportedObject = service;
    [connection resume];
    [g_connections addObject:connection];
    return YES;
}
@end

int main(void) {
    @autoreleasepool {
        g_connections = [[[NSMutableArray alloc] init] retain];
        NSXPCListener *listener = [[NSXPCListener alloc] initWithMachServiceName:@RA_HELPER_SERVICE_NAME];
        RAHelperListener *delegate = [[[RAHelperListener alloc] init] retain];
        listener.delegate = delegate;
        [listener resume];
        NSLog(@"[RetinaAlchemyHelper] 已启动（root=%d），等待调用", geteuid() == 0);
        [[NSRunLoop mainRunLoop] run];
    }
    return 0;
}
