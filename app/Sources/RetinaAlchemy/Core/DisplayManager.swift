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

    /// 菜单里列出的档位：只列 HiDPI 档，且界面大小不超过面板物理像素——
    /// 超过的（如 2K 屏上的"看起来像 3008×1683"）是系统先画一张比面板还大的
    /// 画布再压缩，文字极小、显卡负担重，系统设置里也不给用户看。
    /// 排序 = 界面宽×高字典序降序（第一列数字严格从高到低）。
    static func menuModes(for id: CGDirectDisplayID) -> [DisplayModeInfo] {
        let modes = hidpiModes(for: id)
        guard let panel = panelNativeSize(for: id, hidpi: modes) else { return modes }   // 判不出 = 不封顶
        let panelMax = max(panel.width, panel.height), panelMin = min(panel.width, panel.height)
        var seen = Set<String>()
        var result: [DisplayModeInfo] = []
        for mode in modes.sorted(by: Self.menuOrder) {
            let w = max(mode.pointWidth, mode.pointHeight), h = min(mode.pointWidth, mode.pointHeight)
            guard w <= panelMax, h <= panelMin else { continue }
            // 界面大小与刷新率相同的只留一个（取渲染缓冲更大的）
            if seen.insert("\(mode.pointWidth)x\(mode.pointHeight)@\(Int(mode.refreshRate.rounded()))").inserted {
                result.append(mode)
            }
        }
        return result
    }

    /// 面板的物理原生分辨率（界面点数 1:1 对应面板像素的那个尺寸）。
    /// 三个来源各给一个候选，取较大者：
    /// ① 显示器身份（EDID）自报的原生档——档位表里得有它的踪迹（界面尺寸或
    ///    渲染缓冲等于它）。便宜屏和部分游戏屏的身份信息是乱码或写小了
    ///   （三星 G70D 标准时序最高只写到 1680×1050），所以它只能当"下限"。
    /// ② 系统记录的显示器原生像素格式（DisplayAttributes.NativeFormat*Pixels）：
    ///    4K 高刷屏 P275MV MAX 的 EDID 是乱码，这里记着真值 3840×2160。
    /// ③ 从档位表结构反推：原生档 N 一定带着它的 3/4 和 1/2 两个整数档
    ///   （系统按固定比例生成缩放梯子），"比面板更大"的档没有这种整除关系。
    ///    LG 当前档位表缺原生档时这里会判小，所以它也只是候选之一。
    static func panelNativeSize(for id: CGDirectDisplayID,
                                hidpi modes: [DisplayModeInfo]) -> (width: Int, height: Int)? {
        let uiSizes = Set(modes.map { [max($0.pointWidth, $0.pointHeight), min($0.pointWidth, $0.pointHeight)] })
        let bufferSizes = Set(modes.map { [max($0.pixelWidth, $0.pixelHeight), min($0.pixelWidth, $0.pixelHeight)] })
        func normalized(_ w: Int, _ h: Int) -> [Int] { [max(w, h), min(w, h)] }
        var candidates: [(width: Int, height: Int)] = []

        if let data = try? EDIDInjector.copyEDID(for: id), let edid = EDID(data: data),
           let claimed = edid.panelNativeSize,
           uiSizes.contains(normalized(claimed.width, claimed.height))
               || bufferSizes.contains(normalized(claimed.width, claimed.height)) {
            candidates.append(claimed)
        }
        // ② 系统记录的显示器原生像素格式（序列号为 0 的屏按序列号 0 匹配）
        var nfWidth: Int32 = 0, nfHeight: Int32 = 0
        if ra_native_format_pixels(UInt32(CGDisplaySerialNumber(id)), &nfWidth, &nfHeight) == 1,
           nfWidth > 0, nfHeight > 0 {
            candidates.append((width: Int(nfWidth), height: Int(nfHeight)))
        }
        // ③ 从档位表结构反推
        for pair in uiSizes {
            let w = pair[0], h = pair[1]
            guard w % 4 == 0, h % 4 == 0,
                  uiSizes.contains(normalized(w * 3 / 4, h * 3 / 4)),
                  uiSizes.contains(normalized(w / 2, h / 2)) else { continue }
            candidates.append((width: w, height: h))
        }
        return candidates.max { $0.width * $0.height < $1.width * $1.height }
    }

    /// 菜单排序：界面宽降序 → 界面高降序 → 动态刷新率优先 → 刷新率降序
    static func menuOrder(_ a: DisplayModeInfo, _ b: DisplayModeInfo) -> Bool {
        if a.pointWidth != b.pointWidth { return a.pointWidth > b.pointWidth }
        if a.pointHeight != b.pointHeight { return a.pointHeight > b.pointHeight }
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
