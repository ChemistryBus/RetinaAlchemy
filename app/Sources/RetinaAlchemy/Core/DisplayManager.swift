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

    /// 菜单条目标签：单个数字 = 界面实际大小（用户在屏幕上看到的桌面尺寸，
    /// 即"看起来像多少"）。渲染缓冲（如 5120×2880）是系统内部画布，不进菜单——
    /// 用户要的是"实际分辨率"，不是画布大小。
    var menuLabel: String {
        "\(pointWidth)×\(pointHeight)"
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

    /// 按序列号找活动的外接显示器（注入/重协商前后显示器的临时编号可能变化，
    /// 序列号不变，是跨重协商跟踪同一块屏的可靠依据）
    static func displayID(forSerial serial: UInt32) -> CGDirectDisplayID? {
        activeDisplays().first { !$0.isBuiltIn && CGDisplaySerialNumber($0.id) == serial }?.id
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

    /// 菜单里列出的档位 —— 规则与 SwitchResX 的「Current Resolutions」清单一致
    ///（2026-12-26 用它的程序、它保存的档位表和两张截图逐行核对得出）：
    ///   ① 行标签 = 界面实际大小；HiDPI（Retina）档与普通档**都列**，同尺寸时普通档在前；
    ///   ② 封顶 = 这块屏最大的普通档尺寸（= 显示器能显示的最大分辨率，
    ///      三星 3840×2160、LG 竖屏 1600×2560），超过的"更多空间"档不列；
    ///   ③ 只列系统标记为"原生"的档（IOFlags 的 0x2 位）；系统标为"拉伸/低分辨率"的
    ///      小档位不列——SwitchResX 的清单到 800×600 为止，就是这条在起作用；
    ///   ④ 排序 = 界面宽降序 → 界面高降序 → 刷新率降序。
    /// 实测：三星 38/45 行、LG 26/40 行与截图完全一致、无多余行；缺的行全部是
    /// 系统只经老接口（CGSGetNumberOfDisplayModes）给出的档位，公开接口不提供。
    static func menuModes(for id: CGDirectDisplayID) -> [DisplayModeInfo] {
        let all = allModes(for: id)
        let native = all.filter { Self.isNativeMarked($0, on: id) }
        // 封顶：最大的普通（非 HiDPI）档
        let plain = native.filter { !$0.isHiDPI }
        var result = native
        if let cap = plain.max(by: { $0.pointWidth * $0.pointHeight < $1.pointWidth * $1.pointHeight }) {
            let capW = max(cap.pointWidth, cap.pointHeight), capH = min(cap.pointWidth, cap.pointHeight)
            result = native.filter {
                max($0.pointWidth, $0.pointHeight) <= capW && min($0.pointWidth, $0.pointHeight) <= capH
            }
        }
        var seen = Set<String>()
        return result.sorted(by: Self.menuOrder).filter {
            seen.insert("\($0.pointWidth)x\($0.pointHeight)@\($0.isHiDPI)-\(Int($0.refreshRate.rounded()))").inserted
        }
    }

    /// 系统是否把这个档位标为"原生"（IOFlags 的 0x2 位）。该函数未公开，
    /// 运行时按名字取；取不到时视为通过（宁可多列，不可漏列）。
    static func isNativeMarked(_ info: DisplayModeInfo, on id: CGDirectDisplayID) -> Bool {
        guard let mode = findMode(on: id, matching: info) else { return true }
        typealias GetFlags = @convention(c) (CGDisplayMode?) -> UInt32
        guard let sym = dlsym(dlopen(nil, RTLD_NOW), "CGDisplayModeGetIOFlags") else { return true }
        return unsafeBitCast(sym, to: GetFlags.self)(mode) & 0x2 != 0
    }

    /// 菜单排序：界面宽降序 → 界面高降序 → 动态刷新率优先 → 刷新率降序
    static func menuOrder(_ a: DisplayModeInfo, _ b: DisplayModeInfo) -> Bool {
        if a.pointWidth != b.pointWidth { return a.pointWidth > b.pointWidth }
        if a.pointHeight != b.pointHeight { return a.pointHeight > b.pointHeight }
        if a.isHiDPI != b.isHiDPI { return !a.isHiDPI }   // 同尺寸：普通档在前（与 SwitchResX 一致）
        if a.isDynamicRefresh != b.isDynamicRefresh { return a.isDynamicRefresh }
        return a.refreshRate > b.refreshRate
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
