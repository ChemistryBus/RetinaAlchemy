import Foundation
import CoreGraphics
import CryptoKit
// IOAVService 与 ObjC 桥接层（ra-bridge.m）的声明经 -import-objc-header 引入
//（见 Makefile：app/Sources/CAVService/include/CAVService.h）

// MARK: - EDID 注入引擎（Swift 编排 + ObjC 桥接执行）
//
// 注入/还原/读取的实际 IOKit 调用在 tools/ra-bridge.m（ObjC，内存管理
// 与久经真机验证的 force-edid.m 同源）。Swift 只负责备份、变体生成、
// 与上层状态编排——绕开 Swift/CF 桥接在私有 API 上的边界行为差异。

enum EDIDInjector {

    enum InjectorError: LocalizedError {
        case noExternalDisplay
        case cannotReadEDID
        case injectionFailed
        case resetFailed

        var errorDescription: String? {
            switch self {
            case .noExternalDisplay:
                return L10n.tr("未检测到外接显示器", "No external display detected")
            case .cannotReadEDID:
                return L10n.tr("无法读取显示器 EDID", "Cannot read the display's EDID")
            case .injectionFailed:
                return L10n.tr("注入失败", "Injection failed")
            case .resetFailed:
                return L10n.tr("还原失败", "Reset failed")
            }
        }
    }

    // MARK: 读取 / 备份 / 注入 / 还原

    /// 读取指定显示器当前的 EDID（按其序列号匹配对应显示服务）
    static func copyEDID(for displayID: CGDirectDisplayID) throws -> Data {
        let serial = CGDisplaySerialNumber(displayID)
        var buffer = [UInt8](repeating: 0, count: 512)
        let n = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            return ra_read_edid_for_serial(base.assumingMemoryBound(to: UInt8.self),
                                           raw.count, UInt32(serial))
        }
        guard n > 0 else { throw InjectorError.cannotReadEDID }
        return Data(buffer.prefix(Int(n)))
    }

    /// 备份 EDID 到用户目录（~/Library/Application Support/RetinaAlchemy/EDIDBackups/），
    /// 内容按哈希命名，同一显示器重复备份不会堆积。
    @discardableResult
    static func backup(_ edid: Data) throws -> URL {
        let dir = backupDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: edid).prefix(4)
            .map { String(format: "%02x", $0) }.joined()
        let url = dir.appendingPathComponent("edid-\(hash).bin")
        if !FileManager.default.fileExists(atPath: url.path) {
            try edid.write(to: url, options: .atomic)
        }
        return url
    }

    /// 对**指定显示器**注入 EDID（多屏正确性：绝不波及其他屏）。
    /// 序列号匹配其显示服务；serial = 0 的异类屏退化为全体注入。
    static func inject(_ edid: Data, for displayID: CGDirectDisplayID) throws {
        let serial = UInt32(CGDisplaySerialNumber(displayID))
        let ok = edid.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            return ra_inject_edid_for_serial(base.assumingMemoryBound(to: UInt8.self),
                                             raw.count, serial)
        }
        guard ok == 1 else { throw InjectorError.injectionFailed }
    }

    /// 还原所有外接显示器的原始身份（撤销虚拟 EDID）
    static func resetAll() throws {
        guard ra_reset_edid() == 1 else { throw InjectorError.resetFailed }
    }

    /// EDID 备份目录
    static func backupDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("RetinaAlchemy/EDIDBackups", isDirectory: true)
    }
}
