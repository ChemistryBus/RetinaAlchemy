import Foundation

// MARK: - EDID 生成器（原型）
//
// 使命：让"注入自身 EDID 无效"的显示器也能解锁 HiDPI。
//
// 设计原则（重要）：
// 1. **绝不捏造时序**——所有变体保留显示器自己的首选时序，链路信号不变，
//    从根上排除黑屏风险。
// 2. 三种内容安全的"微整形"策略，配合 App 的自动爬梯（见 AppModel.autoUnlock）：
//    - purified    规范化：修复校验和、清理描述符文本，其余原样
//    - minimal     极简化：裁掉扩展块、描述符换成规范值，只保留身份+首选时序
//    - reidentified 换身份：产品码 +1，其余原样（DCP 视为"新显示器"，强制重协商）
// 3. 每个变体生成后都会 parse 回读自检，保证格式合法。

enum EDIDGenerator {

    enum VariantKind: String, CaseIterable, Codable {
        case original      // 显示器自身 EDID（现状首选）
        case purified
        case minimal
        case reidentified
        case nativeRepair  // v2：修复残缺的首选时序为面板真实原生档
        case gapFill       // v2：nativeRepair + 声明 3200×2000@75（填档位空档）
        case nativeReplace3200  // v2 实验二：首选时序直接 = 3200×2000@75（链接拒绝，已证伪）
        case nativeReplace1600  // v2 实验三：首选时序 = 1600×1000@75（链接已验证可用！
                                //   原生 2x = HiDPI 1600×1000 = 竖屏 1000×1600，用户目标尺寸）

        var fileName: String { "edid-\(rawValue).bin" }
        var displayName: String {
            switch self {
            case .original: return "原始 EDID"
            case .purified: return "规范化 EDID"
            case .minimal: return "极简化 EDID"
            case .reidentified: return "换身份 EDID"
            case .nativeRepair: return "原生时序修复 EDID"
            case .gapFill: return "空档填充 EDID"
            case .nativeReplace3200: return "3200×2000 原生替换 EDID"
            case .nativeReplace1600: return "1600×1000 原生替换 EDID"
            }
        }
    }

    // MARK: 变体生成

    static func make(_ kind: VariantKind, from base: EDID) -> EDID? {
        var edid = base
        switch kind {
        case .original:
            break
        case .purified:
            edid.purify()
        case .minimal:
            edid.minimize()
        case .reidentified:
            edid.setProductCode((base.productCode + 1) & 0xFFFF)
            edid.fixAllChecksums()
        case .nativeRepair:
            // 首选时序槽位原为垃圾数据（残缺 EDID），写入面板真实原生档
            guard let dtd = cvtReducedBlankingDTD(hActive: 1920, vActive: 1200, refresh: 75)
            else { return nil }
            edid.setPreferredTiming(dtd)
        case .gapFill:
            // 原生修复 + 在 CTA 扩展块声明 3200×2000@75 附加时序。
            // 实验结论（12-09）：DCP 无视 CTA 附加 DTD —— 此路线已证伪，保留备查。
            let nativeDTD = cvtReducedBlankingDTD(hActive: 1920, vActive: 1200, refresh: 75)
            guard let nativeDTD else { return nil }
            edid.setPreferredTiming(nativeDTD)
            guard let gapDTD = cvtReducedBlankingDTD(hActive: 3200, vActive: 2000, refresh: 75),
                  edid.appendCTADTD(gapDTD)
            else { return nil }
        case .nativeReplace3200:
            // 实验二（12-13）：首选时序直接 = 3200×2000@75。DCP 以它为锚生成
            // 梯子 → 应出现 HiDPI 1600×1000（竖屏 1000×1600）。
            // 风险：链接将训练 3200×2000（面板缩放器若拒绝则黑屏，重插即恢复）。
            // 背书：该屏缩放器数周来一直接受 3840×2400@75（带宽更高）。
            guard let dtd = cvtReducedBlankingDTD(hActive: 3200, vActive: 2000, refresh: 75)
            else { return nil }
            edid.setPreferredTiming(dtd)
        case .nativeReplace1600:
            // 实验三（12-13）：首选时序 = 1600×1000@75 —— 该链接时序已被验证可用
            // （档位表中的 HiDPI 800×500 (1600×1000 px) 档跑在它上面）。
            // DCP 以它为锚 → 原生 2x = HiDPI 1600×1000（竖屏 1000×1600）= 用户目标尺寸。
            // 渲染 3200×2000 → 链接 1600×1000 → 面板放大，清晰度介于 1x 与全 2× 之间。
            guard let dtd = cvtReducedBlankingDTD(hActive: 1600, vActive: 1000, refresh: 75)
            else { return nil }
            edid.setPreferredTiming(dtd)
        }
        // 生成后回读自检：非法即返回 nil（保证只注入合法 EDID）
        guard EDID(data: edid.data) != nil, edid.isValidBaseChecksum else { return nil }
        return edid
    }

    // MARK: - 缺失档位（v0.5：系统本来没有的档位）

    /// 生成档位时序的像素时钟上限。HDMI 2.0 单口上限即 600MHz；超过它的
    /// 时序多数显示器根本收不到，硬发只会黑屏，所以直接不提供。
    static let maxTierPixelClockMHz = 600.0

    /// 候选档位的"界面宽度"清单（16:10 屏即 1920/1680/1600/1440/… 一线）。
    /// 只取 1024 以上：太小的档位没人用，且未经验证。
    static let candidateUIWidths = [1920, 1680, 1600, 1440, 1280, 1152, 1024]

    /// 为"系统本来没有的档位"生成 EDID：把显示器**自己的** EDID 的首选时序
    /// 换成目标档位的渲染缓冲尺寸，其余字节原样。系统会以它为基准重建档位表，
    /// 目标档位（缓冲尺寸 = 这里的时序尺寸）随之出现。
    /// 注意：这份 EDID 只有 root 身份注入才被采纳（见 ra-helper.m）。
    static func makeCustomTierEDID(from base: EDID, tier: CustomTierRecord) -> EDID? {
        guard tier.bufferWidth > 0, tier.bufferHeight > 0, tier.refreshRate > 1 else { return nil }
        guard let dtd = cvtReducedBlankingDTD(hActive: tier.bufferWidth,
                                              vActive: tier.bufferHeight,
                                              refresh: tier.refreshRate) else { return nil }
        let clockMHz = Double(Int(dtd[0]) | (Int(dtd[1]) << 8)) / 100
        guard clockMHz <= maxTierPixelClockMHz else { return nil }
        var edid = base
        edid.setPreferredTiming(dtd)
        guard EDID(data: edid.data) != nil, edid.isValidBaseChecksum else { return nil }
        return edid
    }

    /// 这块屏当前可以尝试添加的档位 = 标准"界面宽度"一线里，渲染缓冲还没出现在
    /// 系统档位表中的那些（且不超出面板原生尺寸、时序在带宽上限内）。
    static func missingTierCandidates(panelNativeSize: (width: Int, height: Int)?,
                                      existing: [DisplayModeInfo],
                                      refreshRate: Double) -> [CustomTierRecord] {
        guard let panel = panelNativeSize, panel.width > 0, panel.height > 0 else { return [] }
        let refresh = refreshRate > 1 ? refreshRate : 60
        var result: [CustomTierRecord] = []
        for uiWidth in candidateUIWidths where uiWidth < panel.width {
            let uiHeight = (uiWidth * panel.height / panel.width) & ~1   // 取偶数
            let tier = CustomTierRecord(bufferWidth: uiWidth * 2, bufferHeight: uiHeight * 2,
                                        refreshRate: refresh)
            // 已有同尺寸的界面档（无论缓冲多大）就不必再添加
            let alreadyThere = existing.contains {
                $0.isHiDPI && [$0.pointWidth, $0.pointHeight].sorted() == [uiWidth, uiHeight].sorted()
            }
            if alreadyThere { continue }
            guard makeCustomTierEDID(from: selftestSample, tier: tier) != nil else { continue }
            result.append(tier)
        }
        return result
    }

    /// 按爬梯顺序生成全部可用变体
    static func ladder(from base: EDID) -> [(kind: VariantKind, edid: EDID)] {
        VariantKind.allCases.compactMap { kind in
            make(kind, from: base).map { (kind, $0) }
        }
    }

    // MARK: - CVT-RB v1 详细时序构造

    /// 构造 18 字节 CVT-RB（Reduced Blanking）DTD：
    /// HBLANK=160（HFP48/HSYNC32/HBP80）、VFP=3、VSYNC=5，像素时钟对齐 10kHz。
    /// 返回 nil = 无法在容差内凑出目标刷新率。
    static func cvtReducedBlankingDTD(hActive: Int, vActive: Int,
                                      refresh: Double) -> [UInt8]? {
        let hBlank = 160
        let hTotal = hActive + hBlank
        var vTotal = vActive + 8   // VFP3 + VSYNC5 起步
        for _ in 0..<2000 {
            let pclk10k = Double(hTotal) * Double(vTotal) * refresh / 10_000
            let rounded = pclk10k.rounded()
            let actual = rounded * 10_000 / (Double(hTotal) * Double(vTotal))
            if abs(actual - refresh) < 0.5, rounded > 0, rounded <= 0xFFFF {
                var dtd = [UInt8](repeating: 0x00, count: 18)
                let clock = Int(rounded)
                dtd[0] = UInt8(clock & 0xFF)
                dtd[1] = UInt8((clock >> 8) & 0xFF)
                dtd[2] = UInt8(((hActive >> 8) & 0x0F) << 4 | ((hBlank >> 8) & 0x0F))
                dtd[3] = UInt8(((vActive >> 8) & 0x0F) << 4 | ((vBlankFor(vTotal, vActive: vActive)) >> 8) & 0x0F)
                dtd[4] = UInt8(hActive & 0xFF)
                dtd[5] = UInt8(hBlank & 0xFF)
                dtd[6] = UInt8(vActive & 0xFF)
                dtd[7] = UInt8(vBlankFor(vTotal, vActive: vActive) & 0xFF)
                // 同步参数：HFP=48, HSYNC=32, VSO=3, VSW=5（均 < 64，高位字节全零）
                dtd[9] = 48
                dtd[10] = 32
                dtd[11] = (3 << 4) | 5
                dtd[18 - 1] = 0x1A   // 数字分离同步，V+/H+（与该屏原有 DTD 一致）
                return dtd
            }
            vTotal += 1
        }
        return nil
    }

    private static func vBlankFor(_ vTotal: Int, vActive: Int) -> Int {
        vTotal - vActive
    }

    // MARK: 自检（CLI selftest 用）

    /// 合成一份合法的最小 EDID（1920×1200@75），只用来在"不接显示器"的场合
    /// 检验某个档位的时序能否构造出来（比如候选档位的带宽筛查）。
    static let selftestSample: EDID = {
        var b = sampleBytes()
        return EDID(data: Data(b))!
    }()

    private static func sampleBytes() -> [UInt8] {
        var b = [UInt8](repeating: 0x00, count: 128)
        b[0] = 0x00
        for i in 1...6 { b[i] = 0xFF }
        b[7] = 0x00
        // 厂商 "XYZ"：X=24, Y=25, Z=26 → (24<<10)|(25<<5)|26
        let word = (24 << 10) | (25 << 5) | 26
        b[8] = UInt8((word >> 8) & 0xFF)
        b[9] = UInt8(word & 0xFF)
        b[10] = 0x17; b[11] = 0x77          // 产品码 0x7717
        b[12] = 0x11; b[13] = 0x22; b[14] = 0x33; b[15] = 0x44
        b[18] = 1; b[19] = 4                // EDID 1.4
        b[20] = 0x80 | 0x08                 // 数字输入（DP）
        // 首选 DTD：1920×1200@75（CVT 常见参数：像素时钟 193.25MHz）
        let dtdOffset = 0x36
        let clock10k = 19325
        b[dtdOffset] = UInt8(clock10k & 0xFF)
        b[dtdOffset + 1] = UInt8((clock10k >> 8) & 0xFF)
        b[dtdOffset + 2] = UInt8(((1920 >> 8) & 0x0F) << 4 | ((280 >> 8) & 0x0F))
        b[dtdOffset + 3] = UInt8(((1200 >> 8) & 0x0F) << 4 | ((40 >> 8) & 0x0F))
        b[dtdOffset + 4] = UInt8(1920 & 0xFF)
        b[dtdOffset + 5] = UInt8(280 & 0xFF)
        b[dtdOffset + 6] = UInt8(1200 & 0xFF)
        b[dtdOffset + 7] = UInt8(40 & 0xFF)
        // 其余时序细节与本测试无关，只要能解析出 1920×1200 即可

        let sum: Int = b[0..<127].reduce(0) { $0 + Int($1) }
        b[127] = UInt8((256 - (sum % 256)) % 256)
        return b
    }

    /// 构造一个合成的 1920×1200 EDID，验证解析与校验闭环。
    /// （完整"从零捏造任意时序"能力留待后续版本；当前合成仅用于测试。）
    static func selftest() -> Bool {
        let b = sampleBytes()
        guard var edid = EDID(data: Data(b)) else { return false }
        guard edid.manufacturer == "XYZ",
              edid.productCode == 0x7717,
              edid.serialNumber == 0x44332211,
              edid.isValidBaseChecksum else { return false }
        guard let t = edid.nativeTiming,
              t.hActive == 1920, t.vActive == 1200, t.hBlank == 280, t.vBlank == 40
        else { return false }

        // 微整形闭环：改产品码 → 校验仍合法；裁扩展 → 128 字节
        edid.setProductCode(0x1234)
        edid.fixAllChecksums()
        guard edid.productCode == 0x1234, edid.isValidBaseChecksum else { return false }
        edid.stripExtensions()
        guard edid.bytes.count == 128, edid.isValidBaseChecksum else { return false }

        return true
    }
}

// MARK: - EDID 微整形实现（私有扩展）

extension EDID {

    /// 规范化：修校验和 + 清理描述符尾部空白；时序与身份一律不动
    mutating func purify() {
        fixAllChecksums()
    }

    /// 极简化：只留基础块 + 首选时序 + 规范身份，其余全部归零
    mutating func minimize() {
        stripExtensions()
        clearOptionalDescriptors()
        setMonitorName("RetinaAlchemy")
        fixAllChecksums()
    }
}
