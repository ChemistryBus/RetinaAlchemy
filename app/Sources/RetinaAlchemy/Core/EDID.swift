import Foundation

// MARK: - EDID 解析与构建
//
// EDID = 显示器的"身份证"（128 字节基础块 + 可选扩展块）。
// 本文件提供：解析（厂商/型号/序列号/首选时序/扩展块）、校验、
// 以及内容安全的"微整形"修改（改身份字段、清理描述符、裁剪扩展块）。
//
// 设计原则：**绝不修改时序字段**（pixel clock / active / blanking / sync）。
// 时序决定链路信号，改错会黑屏；身份与描述符字段则可以安全调整。

// 一个详细时序描述符（DTD, 18 字节）
struct EDIDTiming {
    var pixelClock10kHz: Int      // 像素时钟，单位 10kHz
    var hActive: Int
    var hBlank: Int
    var vActive: Int
    var vBlank: Int
    var hSyncOffset: Int
    var hSyncWidth: Int
    var vSyncOffset: Int
    var vSyncWidth: Int
    var flags: UInt8              // bit7: 隔行等

    var refreshHz: Double {
        guard hActive + hBlank > 0, vActive + vBlank > 0 else { return 0 }
        let clock = Double(pixelClock10kHz) * 10_000
        let hTotal = Double(hActive + hBlank)
        let vTotal = Double(vActive + vBlank)
        return clock / (hTotal * vTotal)
    }

    static func parse(from bytes: [UInt8], at offset: Int) -> EDIDTiming? {
        guard offset + 18 <= bytes.count else { return nil }
        let clock = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
        guard clock > 0 else { return nil }   // 全零 = 非时序描述符
        // DTD 布局：byte2/3 = H/V Active+Blank 的高 4 位；byte4-7 = 低 8 位
        let hActive = (Int(bytes[offset + 2] >> 4) << 8) | Int(bytes[offset + 4])
        let hBlank = (Int(bytes[offset + 2] & 0x0F) << 8) | Int(bytes[offset + 5])
        let vActive = (Int(bytes[offset + 3] >> 4) << 8) | Int(bytes[offset + 6])
        let vBlank = (Int(bytes[offset + 3] & 0x0F) << 8) | Int(bytes[offset + 7])
        // 同步参数：byte8 打包各 2 位高位，byte9-12 为低 8 位
        let hSyncOffset = ((Int(bytes[offset + 8]) >> 6) << 8) | Int(bytes[offset + 9])
        let hSyncWidth = (((Int(bytes[offset + 8]) >> 4) & 0x03) << 8) | Int(bytes[offset + 10])
        let vSyncOffset = (((Int(bytes[offset + 8]) >> 2) & 0x03) << 8) | Int(bytes[offset + 11])
        let vSyncWidth = ((Int(bytes[offset + 8]) & 0x03) << 8) | Int(bytes[offset + 12])
        return EDIDTiming(
            pixelClock10kHz: clock,
            hActive: hActive, hBlank: hBlank, vActive: vActive, vBlank: vBlank,
            hSyncOffset: hSyncOffset, hSyncWidth: hSyncWidth,
            vSyncOffset: vSyncOffset, vSyncWidth: vSyncWidth,
            flags: bytes[offset + 14]
        )
    }
}

struct EDID {
    private(set) var bytes: [UInt8]

    // MARK: 校验与初始化

    init?(data: Data) {
        let b = [UInt8](data)
        // 基础块头：00 FF FF FF FF FF FF 00
        let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        guard b.count >= 128, Array(b[0..<8]) == header else { return nil }
        self.bytes = b
    }

    var isValidBaseChecksum: Bool {
        baseBlock.reduce(0) { $0 + Int($1) } % 256 == 0
    }

    var baseBlock: ArraySlice<UInt8> { bytes.prefix(128) }
    var extensionCount: Int { Int(bytes[126]) }
    var totalByteCount: Int { 128 * (1 + extensionCount) }
    var isTruncated: Bool { bytes.count < totalByteCount }

    // MARK: 身份字段

    /// 厂商三字母（如 "LG"），由 16 位 PnP ID 解出
    var manufacturer: String {
        let word = (Int(bytes[8]) << 8) | Int(bytes[9])
        let letters = [(word >> 10) & 0x1F, (word >> 5) & 0x1F, word & 0x1F]
        return String(letters.compactMap { n in
            n >= 1 && n <= 26 ? Character(UnicodeScalar(UInt8(64 + n))) : nil
        })
    }

    var productCode: Int { Int(bytes[10]) | (Int(bytes[11]) << 8) }
    var serialNumber: UInt32 {
        UInt32(bytes[12]) | (UInt32(bytes[13]) << 8)
            | (UInt32(bytes[14]) << 16) | (UInt32(bytes[15]) << 24)
    }
    var edidVersion: String { "\(bytes[18]).\(bytes[19])" }

    /// 描述符文本（监控名称 / 序列号字符串等）
    private func descriptorText(type: UInt8) -> String? {
        for offset in [0x48, 0x5A, 0x6C] {
            guard bytes[offset] == 0x00, bytes[offset + 1] == 0x00,
                  bytes[offset + 3] == type else { continue }
            let raw = bytes[(offset + 5)..<(offset + 18)]
                .filter { $0 >= 0x20 && $0 < 0x7F }
            if !raw.isEmpty {
                return String(bytes: raw, encoding: .ascii)
            }
        }
        return nil
    }

    var monitorName: String? { descriptorText(type: 0xFC) }
    var serialText: String? { descriptorText(type: 0xFF) }

    /// 首选时序（原生分辨率档）。
    /// 注意：不少便宜显示器的这个槽位填的是垃圾数据（本项目的 LG 就是！），
    /// 真实档位往往在标准时序槽里。解析结果请配合 isSaneTiming 使用。
    var nativeTiming: EDIDTiming? { EDIDTiming.parse(from: bytes, at: 0x36) }

    /// 首选时序是否合理（用于识别"垃圾 DTD"）
    var isSaneTiming: Bool {
        guard let t = nativeTiming else { return false }
        return (640...8192).contains(t.hActive) && (480...4320).contains(t.vActive)
            && (24...240).contains(t.refreshHz)
    }

    /// 标准时序槽（8 × 2 字节）：X = (byte0 + 31) × 8，byte1 高 2 位 = 宽高比，
    /// 低 6 位 = 刷新率 - 60。很多残缺 EDID 的真实档位藏在这里。
    var standardTimings: [(h: Int, v: Int, refresh: Double)] {
        var result: [(Int, Int, Double)] = []
        for slot in 0..<8 {
            let b0 = bytes[0x26 + slot * 2]
            let b1 = bytes[0x27 + slot * 2]
            if b0 == 0x01 && b1 == 0x01 { continue }   // 未使用槽
            let h = (Int(b0) + 31) * 8
            guard h >= 640, h <= 2288 else { continue }
            let aspectCode = b1 >> 6
            let v: Int
            switch aspectCode {
            case 0: v = h * 10 / 16   // 16:10
            case 1: v = h * 3 / 4     // 4:3
            case 2: v = h * 4 / 5     // 5:4
            default: v = h * 9 / 16   // 16:9
            }
            let refresh = Double(b1 & 0x3F) + 60
            result.append((h, v, refresh))
        }
        return result
    }

    /// 面板原生尺寸：取 EDID 里最大的一个可信时序。
    /// 不少便宜显示器的首选时序槽是垃圾数据（见 nativeTiming 注释），
    /// 所以标准时序槽里的大尺寸也一并参与比较。
    var panelNativeSize: (width: Int, height: Int)? {
        var candidates: [(Int, Int)] = []
        if isSaneTiming, let t = nativeTiming { candidates.append((t.hActive, t.vActive)) }
        for st in standardTimings where st.h >= 1280 { candidates.append((st.h, st.v)) }
        guard let biggest = candidates.max(by: { $0.0 * $0.1 < $1.0 * $1.1 }) else { return nil }
        return (width: biggest.0, height: biggest.1)
    }

    // MARK: 校验与修复

    /// 重算基础块校验和（byte 127），使整块求和 ≡ 0 (mod 256)
    mutating func fixBaseChecksum() {
        let sum = bytes.prefix(127).reduce(0) { $0 + Int($1) }
        bytes[127] = UInt8((256 - (sum % 256)) % 256)
    }

    /// 重算所有扩展块各自的校验和（每块末字节）
    mutating func fixExtensionChecksums() {
        var offset = 128
        while offset + 128 <= bytes.count {
            let end = offset + 127
            let sum = bytes[offset..<end].reduce(0) { $0 + Int($1) }
            bytes[end] = UInt8((256 - (sum % 256)) % 256)
            offset += 128
        }
    }

    /// 全量校验修复
    mutating func fixAllChecksums() {
        fixBaseChecksum()
        fixExtensionChecksums()
    }

    // MARK: 内容安全的微整形（绝不碰时序）

    mutating func setProductCode(_ code: Int) {
        bytes[10] = UInt8(code & 0xFF)
        bytes[11] = UInt8((code >> 8) & 0xFF)
    }

    mutating func setSerialNumber(_ serial: UInt32) {
        bytes[12] = UInt8(serial & 0xFF)
        bytes[13] = UInt8((serial >> 8) & 0xFF)
        bytes[14] = UInt8((serial >> 16) & 0xFF)
        bytes[15] = UInt8((serial >> 24) & 0xFF)
    }

    /// 设置监控名称描述符（≤13 字符，ASCII）
    mutating func setMonitorName(_ name: String) {
        let trimmed = String(name.prefix(13))
        let slot = 0x48   // 使用第二个描述符槽
        bytes[slot] = 0x00; bytes[slot + 1] = 0x00
        bytes[slot + 2] = 0x00
        bytes[slot + 3] = 0xFC   // Monitor Name
        bytes[slot + 4] = 0x00
        var text = Array(trimmed.utf8)
        text.append(0x0A)        // 规范以 \n 结尾，不足补空格
        while text.count < 13 { text.append(0x20) }
        for (i, ch) in text.enumerated() { bytes[slot + 5 + i] = ch }
    }

    /// 裁掉全部扩展块（保留 128 字节基础块）
    mutating func stripExtensions() {
        bytes = Array(bytes.prefix(128))
        bytes[126] = 0x00
    }

    /// 清空三个非首选描述符槽（未使用描述符 = 全零）
    mutating func clearOptionalDescriptors() {
        for slot in [0x48, 0x5A, 0x6C] {
            for i in 0..<18 { bytes[slot + i] = 0x00 }
        }
    }

    // MARK: - 时序写入（EDID 生成器 v2：档位空档实验路径）
    //
    // 安全边界：首选时序只写**面板真实原生档**（链接训练必然成功）；
    // 新档位通过 CTA 扩展块的附加 DTD 声明——显示缓冲超过原生的档位
    // 由 DCP 合成缩放，链接保持在原生时序，与现有 3840×2400 档同机制。

    /// 写入首选详细时序（18 字节 DTD，0x36 槽位）并修校验和
    mutating func setPreferredTiming(_ dtd: [UInt8]) {
        precondition(dtd.count == 18, "DTD 必须为 18 字节")
        for (i, b) in dtd.enumerated() { bytes[0x36 + i] = b }
        fixAllChecksums()
    }

    /// 向 CTA-861 扩展块追加一个详细时序声明（附加 DTD）。
    /// 返回 false = 无扩展块或无空位（不影响原 EDID）。
    @discardableResult
    mutating func appendCTADTD(_ dtd: [UInt8]) -> Bool {
        guard extensionCount >= 1, bytes.count >= 256 else { return false }
        let ext = 128
        guard bytes[ext] == 0x02 else { return false }   // CTA-861 类型
        var pos = ext + Int(bytes[ext + 2])              // DTD 区起点（块内偏移）
        while pos + 18 <= ext + 125 {
            let clock = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8)
            if clock == 0 { break }                      // 到达空闲填充区
            pos += 18
        }
        guard pos + 18 <= ext + 125 else { return false }
        for (i, b) in dtd.enumerated() { bytes[pos + i] = b }
        fixAllChecksums()
        return true
    }
    var data: Data { Data(bytes) }
}
