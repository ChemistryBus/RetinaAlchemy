import Foundation
import CoreGraphics

// MARK: - 数据模型

/// 一个显示档位：点尺寸（UI 尺寸）、像素尺寸、刷新率
struct DisplayModeInfo: Identifiable, Hashable {
    let pointWidth: Int
    let pointHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double

    /// HiDPI 判定：像素数 ≠ 点数（CGDisplayModeIsHiDPI 未导出符号，用此定义）
    var isHiDPI: Bool {
        pixelWidth != pointWidth || pixelHeight != pointHeight
    }

    /// 动态刷新率（ProMotion / VRR）：macOS 对可变刷新率档位返回 0
    var isDynamicRefresh: Bool {
        refreshRate < 1.0
    }

    /// 刷新率标签：固定档 "@75Hz"，动态档 "@动态"
    var refreshLabel: String {
        isDynamicRefresh
            ? L10n.tr("@动态", "@Dynamic")
            : "@\(Int(refreshRate.rounded()))Hz"
    }

    var id: String {
        "\(pointWidth)x\(pointHeight)@\(refreshRate)-\(pixelWidth)x\(pixelHeight)"
    }

    /// 几何参数是否与另一档位一致（刷新率容差 0.5Hz；动态档 0 与 0 相互匹配）
    func matches(_ other: DisplayModeInfo) -> Bool {
        let points = pointWidth == other.pointWidth && pointHeight == other.pointHeight
        let pixels = pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
        return points && pixels && abs(refreshRate - other.refreshRate) < 0.5
    }

    /// 渲染缓冲与 UI 的倍率说明（帮用户读懂"括号里的 px"）
    var clarityNote: String {
        let ratio = pointWidth > 0 ? Double(pixelWidth) / Double(pointWidth) : 1
        switch ratio {
        case 2.0:
            return L10n.tr("2× 超采样（HiDPI 清晰档）", "2× supersampled (HiDPI, sharp)")
        case 1.0:
            return L10n.tr("1×（无超采样，会模糊）", "1× (no supersampling, blurry)")
        default:
            return String(format: L10n.tr("%.1f× 缩放", "%.1f× scale"), ratio)
        }
    }

    /// 菜单条目标签——与 macOS 系统设置的标注口径一致：
    /// HiDPI 缩放档以**渲染缓冲尺寸**为主标签（系统设置就是这么标的，
    /// 如 MacBook Pro 显示"3600×2338"），UI 尺寸放括号；
    /// 1x 档以 UI 尺寸为主，明确标注模糊。
    var menuLabel: String {
        if isHiDPI {
            return "\(pixelWidth)×\(pixelHeight)（UI \(pointWidth)×\(pointHeight)）"
        }
        return "\(pointWidth)×\(pointHeight)（1x，模糊）"
    }

    /// 档位描述，如 "HiDPI 1920×1200（3840×2400 px）@75Hz"；
    /// 动态刷新率档显示 "@动态"
    var chineseDescription: String {
        L10n.tr("HiDPI \(pointWidth)×\(pointHeight)（\(pixelWidth)×\(pixelHeight) px）\(refreshLabel)",
                "HiDPI \(pointWidth)×\(pointHeight) (\(pixelWidth)×\(pixelHeight) px) \(refreshLabel)")
    }
}

/// 一台活动显示器
struct DisplayUnit: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let isBuiltIn: Bool
    let current: DisplayModeInfo

    var roleDescription: String {
        L10n.tr(isBuiltIn ? "内建显示器" : "外接显示器",
                isBuiltIn ? "Built-in Display" : "External Display")
    }
    var isHiDPICurrent: Bool { current.isHiDPI }
    var currentDescription: String {
        let prefix = isHiDPICurrent ? "HiDPI" : "1x"
        return "\(prefix) \(current.pointWidth)×\(current.pointHeight) \(current.refreshLabel)"
    }
}

// MARK: - 显示器管理（纯公开 CoreGraphics API）

enum DisplayManager {

    /// 枚举当前所有活动显示器
    static func activeDisplays() -> [DisplayUnit] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return (0..<Int(count)).compactMap { i in
            let id = ids[i]
            guard let current = copyCurrentMode(for: id) else { return nil }
            let builtin = CGDisplayIsBuiltin(id) != 0
            return DisplayUnit(id: id, isBuiltIn: builtin, current: current)
        }
    }

    /// 外接显示器列表
    static func externalDisplays() -> [DisplayUnit] {
        activeDisplays().filter { !$0.isBuiltIn }
    }

    /// 显示器身份键（厂商-序列号；无序列号时退化为厂商+分辨率）。
    /// 重新插拔/重注入 EDID 后保持稳定，用于按显示器记住偏好。
    static func identityKey(for id: CGDirectDisplayID) -> String {
        let vendor = CGDisplayVendorNumber(id)
        let serial = CGDisplaySerialNumber(id)
        if serial != 0 {
            return "\(vendor)-\(serial)"
        }
        let w = CGDisplayPixelsWide(id)
        let h = CGDisplayPixelsHigh(id)
        return "\(vendor)-0-\(w)x\(h)"
    }

    /// 某显示器的 HiDPI 档位数（0 = 未解锁）
    static func hidpiModeCount(for id: CGDirectDisplayID) -> Int {
        hidpiModes(for: id).count
    }

    /// 枚举 HiDPI 档位。注意：必须带 kCGDisplayShowDuplicateLowResolutionModes
    /// 选项，否则 macOS 默认把 HiDPI 档全部隐藏（重要坑位）。
    static func hidpiModes(for id: CGDirectDisplayID) -> [DisplayModeInfo] {
        allModes(for: id).filter { $0.isHiDPI }
    }

    /// 枚举全部档位（同一几何参数+刷新率的重复档位去重——DCP 会从不同时序源
    /// 生成外观相同的档位，不去重会导致菜单出现一模一样的两行）
    static func allModes(for id: CGDirectDisplayID) -> [DisplayModeInfo] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let array = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else {
            return []
        }
        var seen = Set<String>()
        var result: [DisplayModeInfo] = []
        for mode in array {
            let info = modeInfo(from: mode)
            let key = info.id
            if seen.insert(key).inserted {
                result.append(info)
            }
        }
        return result
    }

    /// 把某显示器切到指定档位（在系统当前可见档位中重新匹配后应用）。
    /// permanent=false 时为临时切换：重启 / 重插线 / 睡眠唤醒自动还原。
    @discardableResult
    static func switchTo(_ target: DisplayModeInfo, on id: CGDirectDisplayID,
                         permanent: Bool = false) -> Bool {
        let modeRef = findMode(on: id, matching: target)
        guard let modeRef else { return false }

        var config: CGDisplayConfigRef?
        let beginResult = CGBeginDisplayConfiguration(&config)
        guard beginResult == .success, let config else { return false }

        CGConfigureDisplayWithDisplayMode(config, id, modeRef, nil)
        let option: CGConfigureOption = permanent ? .permanently : .forAppOnly
        return CGCompleteDisplayConfiguration(config, option) == .success
    }

    // MARK: 私有

    private static func copyCurrentMode(for id: CGDirectDisplayID) -> DisplayModeInfo? {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        return modeInfo(from: mode)
    }

    private static func modeInfo(from mode: CGDisplayMode) -> DisplayModeInfo {
        DisplayModeInfo(
            pointWidth: mode.width,
            pointHeight: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate
        )
    }

    private static func findMode(on id: CGDirectDisplayID,
                                 matching target: DisplayModeInfo) -> CGDisplayMode? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let array = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else {
            return nil
        }
        for mode in array where sameGeometry(mode, target) {
            return mode
        }
        return nil
    }

    private static func sameGeometry(_ mode: CGDisplayMode, _ target: DisplayModeInfo) -> Bool {
        let pointsMatch = mode.width == target.pointWidth && mode.height == target.pointHeight
        let pixelsMatch = mode.pixelWidth == target.pixelWidth
            && mode.pixelHeight == target.pixelHeight
        let refreshMatches = abs(mode.refreshRate - target.refreshRate) < 0.5
        return pointsMatch && pixelsMatch && refreshMatches
    }
}
