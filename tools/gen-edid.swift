// gen-edid.swift — EDID 生成器命令行工具（诊断与实验用）
//
// 用法:
//   gen-edid parse <file.bin>           解析并打印 EDID 信息
//   gen-edid variants <file.bin>        生成全部变体写入 /tmp/ra-variants/
//   gen-edid inject <file.bin>          注入指定 EDID（与 force-edid 等价）
//   gen-edid reset                      还原所有外接显示器原始身份
//   gen-edid ladder                     爬梯实验：原始→purified→minimal→
//                                       reidentified，每步注入并统计 HiDPI 档位数
//   gen-edid selftest                   解析/整形闭环自检
//   gen-edid helper <status|install|uninstall|ping|inject|reset>
//                                       系统助手（特权注入）的安装与探测
//
// 说明: parse/variants/selftest 纯数据操作；inject/ladder 需要接显示器。
// 注入/还原/读取经 ObjC 桥接层（ra-bridge.m，与 force-edid.m 同源）。
import Foundation
import CoreGraphics

func loadEDID(_ path: String) -> EDID? {
    guard let data = FileManager.default.contents(atPath: path),
          let edid = EDID(data: data) else {
        print("❌ 无法读取或解析 EDID: \(path)")
        return nil
    }
    return edid
}

func describe(_ edid: EDID) {
    print("  厂商: \(edid.manufacturer)  产品码: 0x\(String(edid.productCode, radix: 16))")
    print("  序列号: \(edid.serialNumber)\(edid.serialText.map { "  S/N: \($0)" } ?? "")")
    print("  名称: \(edid.monitorName ?? "(无)")  EDID: \(edid.edidVersion)")
    print("  扩展块: \(edid.extensionCount)  校验和: \(edid.isValidBaseChecksum ? "OK" : "BAD")")
    if let t = edid.nativeTiming, edid.isSaneTiming {
        print("  原生时序: \(t.hActive)×\(t.vActive) @\(String(format: "%.0f", t.refreshHz))Hz（像素时钟 \(t.pixelClock10kHz * 10)kHz）")
    } else if edid.nativeTiming != nil {
        print("  原生时序: ⚠️ 槽位数据异常（残缺 EDID），真实档位见标准时序")
    } else {
        print("  原生时序: ❌ 缺失")
    }
    let st = edid.standardTimings
    if !st.isEmpty {
        let list = st.map { "\($0.h)×\($0.v)@\($0.refresh == floor($0.refresh) ? String(format: "%.0f", $0.refresh) : String(format: "%.0f", $0.refresh))Hz" }
            .joined(separator: ", ")
        print("  标准时序: \(list)")
    }
}

func inject(_ edid: EDID, serial: UInt32? = nil) -> Bool {
    edid.data.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        if let serial {
            return ra_inject_edid_for_serial(base.assumingMemoryBound(to: UInt8.self),
                                             raw.count, serial) == 1
        }
        return ra_inject_edid(base.assumingMemoryBound(to: UInt8.self), raw.count) == 1
    }
}

// MARK: - 自动体检与自动修复（不依赖人眼）

struct ModeSnapshot {
    let w: Int, h: Int, pw: Int, ph: Int, rr: Double
    var isHiDPI: Bool { pw != w || ph != h }
    var area: Int { pw * ph }
    var id: String { "\(w)x\(h)@\(Int(rr))-\(pw)x\(ph)" }
    var label: String {
        let rrLabel = rr < 1.0 ? "@动态" : "@\(Int(rr))Hz"
        return "\(w)×\(h) (\(pw)×\(ph) px) \(rrLabel)"
    }
}

private func allExternalDisplayIDs() -> [CGDirectDisplayID] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
    return (0..<Int(count)).filter { CGDisplayIsBuiltin(ids[$0]) == 0 }.map { ids[$0] }
}

private func externalDisplayID() -> CGDirectDisplayID? {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
    for i in 0..<Int(count) where CGDisplayIsBuiltin(ids[i]) == 0 { return ids[i] }
    return nil
}

private func allModes(_ d: CGDirectDisplayID) -> [ModeSnapshot] {
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    guard let array = CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode] else { return [] }
    return array.map { m in
        ModeSnapshot(w: Int(m.width), h: Int(m.height),
                     pw: Int(m.pixelWidth), ph: Int(m.pixelHeight),
                     rr: m.refreshRate)
    }
}

private func currentMode(_ d: CGDirectDisplayID) -> ModeSnapshot? {
    guard let m = CGDisplayCopyDisplayMode(d) else { return nil }
    return ModeSnapshot(w: Int(m.width), h: Int(m.height),
                        pw: Int(m.pixelWidth), ph: Int(m.pixelHeight),
                        rr: m.refreshRate)
}

private func switchMode(_ d: CGDirectDisplayID, to target: ModeSnapshot) -> Bool {
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    guard let array = CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode],
          let ref = array.first(where: {
              Int($0.width) == target.w && Int($0.height) == target.h
                  && Int($0.pixelWidth) == target.pw && Int($0.pixelHeight) == target.ph
                  && abs($0.refreshRate - target.rr) < 0.5
          })
    else { return false }
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
    CGConfigureDisplayWithDisplayMode(config, d, ref, nil)
    // 会话级生效：虚拟 EDID 档位不可交给系统持久化（重放会被错认成 1x）
    return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
}

private func loadPreferences() -> AppSettings {
    AppSettings.load()
}

/// 体检：全部程序化判据，输出 PASS/FAIL 与处方
func doctor() -> Int {
    var failures = 0
    func check(_ name: String, _ ok: Bool, _ remedy: String = "") {
        print("  [\(ok ? "PASS" : "FAIL")] \(name)\(ok ? "" : " → \(remedy)")")
        if !ok { failures += 1 }
    }

    print("== RetinaAlchemy 自动体检 ==")
    guard let d = externalDisplayID() else {
        print("  [FAIL] 未检测到外接显示器 → 插上显示器后重试")
        return 1
    }
    let modes = allModes(d)
    let current = currentMode(d)
    let hidpiModes = modes.filter { $0.isHiDPI }
    let top = hidpiModes.max { $0.area < $1.area }
    let prefs = loadPreferences()

    // 深层判据先行：档位表是否健康（EDID 原生档的 2x 变体存在）
    var edid2xOk = true
    var buffer = [UInt8](repeating: 0, count: 512)
    let n = buffer.withUnsafeMutableBytes { raw -> Int32 in
        guard let base = raw.baseAddress else { return 0 }
        return ra_read_edid(base.assumingMemoryBound(to: UInt8.self), raw.count)
    }
    if n > 0, let edid = EDID(data: Data(buffer.prefix(Int(n)))) {
        var candidates: [(Int, Int)] = []
        if edid.isSaneTiming, let t = edid.nativeTiming { candidates.append((t.hActive, t.vActive)) }
        for st in edid.standardTimings where st.h >= 1280 { candidates.append((st.h, st.v)) }
        if let native = candidates.max(by: { $0.0 * $0.1 < $1.0 * $1.1 }) {
            let expectedTop = native.0 * 2
            let hasExpectedTop = hidpiModes.contains { $0.pw == expectedTop }
            edid2xOk = hasExpectedTop
            check("档位表含 EDID 原生档的 2x 变体（\(expectedTop)×\(native.1 * 2) px）",
                  hasExpectedTop,
                  "缺失 = 档位表已塌缩 → 重新插拔视频线重建")
        }
    }

    check("外接显示器已连接（共 \(allExternalDisplayIDs().count) 台）", true)
    // 多屏概览：每台外接屏一行状态
    for d2 in allExternalDisplayIDs() {
        let ms = allModes(d2)
        let hd = ms.filter { $0.isHiDPI }.count
        let cur = currentMode(d2)
        let tag = cur.map { $0.isHiDPI ? "HiDPI" : "1x" } ?? "?"
        print("  [MULTI] Display \(d2)：\(hd) 档 HiDPI，当前 \(cur?.label ?? "?") [\(tag)]")
    }
    check("HiDPI 档位已解锁（\(hidpiModes.count) 档）", hidpiModes.count >= 10,
          "档位过少：注入可能未完成 → 重新插拔视频线让 App 自动解锁")
    if let current {
        check("当前档位为 HiDPI（\(current.label)）", current.isHiDPI,
              "当前是 1x 粗糙档 → 运行 gen-edid fix 或在 App 中选档")
    }
    if let top {
        // 表健康时"当前≠最高清档"是用户的刻意选择（如"更多空间"），只提示不计失败
        if edid2xOk {
            print("  [INFO] 最高清档可用（\(top.label)）；当前档位为用户选择：\(current.map { $0.label } ?? "?")")
        } else {
            check("原生最高清档在档位表中（\(top.label)）", false,
                  "档位表已塌缩 → 重新插拔视频线")
        }
    }

    // 偏好核对
    if let d2 = externalDisplayID() {
        let key = {
            let vendor = CGDisplayVendorNumber(d2)
            let serial = CGDisplaySerialNumber(d2)
            return serial != 0 ? "\(vendor)-\(serial)" : "\(vendor)-0"
        }()
        if let pref = prefs.displayPreferences[key] {
            let prefMode = ModeSnapshot(w: pref.pointWidth, h: pref.pointHeight,
                                        pw: pref.pixelWidth, ph: pref.pixelHeight,
                                        rr: pref.refreshRate)
            let available = hidpiModes.contains { $0.id == prefMode.id }
            check("记住的偏好档位（\(prefMode.label)）", true)
            check("偏好档位在当前档位表中", available,
                  "偏好档暂不可用（档位表塌缩）→ 重新插拔视频线后自动恢复")
            if let current, available, current.id != prefMode.id {
                // 档位表健康时，"偏好≠当前"多半是用户在系统设置里手动换过档
                // （我们的偏好记录不会随之更新）——只提示，不计失败
                if edid2xOk {
                    print("  [INFO] 当前档位与记住的偏好不同（偏好 \(prefMode.label)）——若为系统设置中所改属正常；要回到偏好档可运行 gen-edid fix")
                } else {
                    check("当前档位 = 记住的偏好", false,
                          "运行 gen-edid fix 自动回到记住的档位")
                }
            }
        } else {
            print("  [INFO] 该显示器暂无记住的偏好档位（首次使用属正常）")
        }
    }
    print(failures == 0 ? "== 总体：PASS ✅ ==" : "== 总体：FAIL（\(failures) 项）==")
    return failures
}

/// 自动修复：确保解锁 → 应用记住的偏好（或原生最高清档）→ 程序化验证
func fix() -> Int {
    print("== RetinaAlchemy 自动修复 ==")
    guard let d = externalDisplayID() else {
        print("  ❌ 未检测到外接显示器")
        return 1
    }
    var modes = allModes(d)
    var hidpi = modes.filter { $0.isHiDPI }

    // 1. 未解锁则注入原始 EDID（双采样等待协商）
    if hidpi.count < 10 {
        print("  HiDPI 档位不足（\(hidpi.count) 档），注入显示器自身 EDID…")
        guard let data = FileManager.default.contents(atPath: "backups/lg-original.bin"),
              let base = EDID(data: data), inject(base) else {
            print("  ❌ 注入失败（找不到备份或 IOKit 拒绝）")
            return 1
        }
        Thread.sleep(forTimeInterval: 3.0)
        modes = allModes(d)
        hidpi = modes.filter { $0.isHiDPI }
        Thread.sleep(forTimeInterval: 1.5)
        modes = allModes(d)
        hidpi = modes.filter { $0.isHiDPI }
        print("  注入后 HiDPI 档位：\(hidpi.count)")
        guard hidpi.count >= 10 else {
            print("  ❌ 注入后仍无 HiDPI 档位 → 请重新插拔视频线后重试")
            return 1
        }
    }

    let top = hidpi.max { $0.area < $1.area }
    guard let top else { return 1 }
    guard top.isHiDPI, allModes(d).contains(where: { $0.id == top.id }) else {
        print("  ❌ 原生最高清档（\(top.label)）不在档位表中 → 档位表塌缩，请重新插拔视频线")
        return 1
    }

    // 2. 目标档位：记住的偏好优先，否则原生最高清档
    let prefs = loadPreferences()
    var target = top
    var targetName = "原生最高清档"
    if let key = { () -> String? in
        let vendor = CGDisplayVendorNumber(d)
        let serial = CGDisplaySerialNumber(d)
        return serial != 0 ? "\(vendor)-\(serial)" : nil
    }(), let pref = prefs.displayPreferences[key] {
        let prefMode = ModeSnapshot(w: pref.pointWidth, h: pref.pointHeight,
                                    pw: pref.pixelWidth, ph: pref.pixelHeight,
                                    rr: pref.refreshRate)
        if hidpi.contains(where: { $0.id == prefMode.id }) {
            target = prefMode
            targetName = "记住的偏好档位"
        }
    }

    // 3. 应用并程序化验证
    let before = currentMode(d)
    if let before, before.id == target.id {
        print("  当前已处于目标档位（\(target.label)）")
    } else if switchMode(d, to: target) {
        Thread.sleep(forTimeInterval: 1.2)
    } else {
        print("  ❌ 切换 API 失败")
        return 1
    }
    let after = currentMode(d)
    if let after, after.id == target.id {
        print("  ✅ 已验证落位：\(targetName) \(target.label)")
        print("== 总体：PASS ✅ ==")
        return 0
    }
    print("  ❌ 切换后未验证到目标档位（当前：\(after?.label ?? "?")）")
    return 1
}

func hidpiCount() -> Int {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return 0 }
    for i in 0..<Int(count) where CGDisplayIsBuiltin(ids[i]) == 0 {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let array = CGDisplayCopyAllDisplayModes(ids[i], opts) as? [CGDisplayMode] else { continue }
        return array.filter {
            $0.pixelWidth != $0.width || $0.pixelHeight != $0.height
        }.count
    }
    return 0
}

@main
struct GenEdidCLI {
    static func main() async {
        setbuf(stdout, nil)   // 崩溃时也能看到已打印的步骤
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("用法: gen-edid <doctor|fix|parse|variants|inject|reset|ladder|selftest|helper|agent> [参数]")
            exit(1)
        }

        switch args[1] {
        case "brightness":
            // 亮度控制（VESA DDC/CI）：brightness read <序列号> | brightness set <序列号> <0-100>
            guard args.count >= 3 else {
                print("用法: gen-edid brightness <read|set> <序列号> [0-100]")
                exit(1)
            }
            let serial = UInt32(args[3]) ?? 0
            guard serial != 0 else { print("❌ 序列号无效"); exit(1) }
            if args[2] == "read" {
                var cur: UInt32 = 0, max: UInt32 = 0
                let ok = ra_ddc_read_brightness_for_serial(serial, &cur, &max) != 0
                print(ok ? "✅ 亮度：\(cur)/\(max)（\(Int(Double(cur)/Double(max)*100))%）"
                         : "❌ 读取失败（该屏可能不支持 DDC，或 HDMI 通道不透传）")
                exit(ok ? 0 : 1)
            } else if args[2] == "set" {
                guard args.count >= 5, let pct = Int(args[4]), pct >= 0, pct <= 100 else {
                    print("用法: gen-edid brightness set <序列号> <0-100>")
                    exit(1)
                }
                let ok = ra_ddc_write_brightness_for_serial(serial, UInt32(pct)) != 0
                print(ok ? "✅ 亮度已设为 \(pct)%" : "❌ 写入失败")
                exit(ok ? 0 : 1)
            }
            print("未知子命令 \(args[2])")
            exit(1)

        case "doctor":
            exit(Int32(doctor()))

        case "fix":
            exit(Int32(fix()))

        case "selftest":
            let ok = EDIDGenerator.selftest()
            print(ok ? "✅ selftest 通过" : "❌ selftest 失败")
            exit(ok ? 0 : 1)

        case "parse":
            guard args.count >= 3, let edid = loadEDID(args[2]) else { exit(1) }
            describe(edid)

        case "variants":
            guard args.count >= 3, let base = loadEDID(args[2]) else { exit(1) }
            let dir = URL(fileURLWithPath: "/tmp/ra-variants", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (kind, edid) in EDIDGenerator.ladder(from: base) {
                let url = dir.appendingPathComponent(kind.fileName)
                try? edid.data.write(to: url)
                print("✅ \(kind.displayName) -> \(url.path)（\(edid.data.count) 字节）")
                describe(edid)
                print("")
            }

        case "inject":
            guard args.count >= 3, let edid = loadEDID(args[2]) else { exit(1) }
            // 可选第 3 参 = 目标序列号（定点注入）；省略 = 全体注入
            let serial: UInt32? = args.count >= 4 ? UInt32(args[3]) : nil
            print(inject(edid, serial: serial) ? "✅ 注入完成\(serial.map { "（目标序列号 \($0)）" } ?? "")" : "❌ 注入失败")

        case "agent":
            // 无界面后台代理：单次运行后退出。
            // LaunchAgent 每 60 秒拉起一次：有屏要处理 → 解锁 → 恢复缺失档位 →
            // 回档 → 退出；无事可做 → 立即退出（平时零开销）。
            // 流程与 App 共用 TierEngine（同一套逻辑，结果同样程序核对）。
            var settings = AppSettings.load()
            let helperInstalled = HelperManager.isInstalled
            func needsWork() -> Bool {
                let externals = DisplayManager.externalDisplays()
                guard !externals.isEmpty,
                      !externals.contains(where: { CGDisplayIsAsleep($0.id) != 0 }) else { return false }
                // 睡眠防护：显示器休眠期间不动手（唤醒重协商时档位表短暂残缺，
                // 旧版会误判"未解锁"→ 注入 → 落回默认档，即 2026-12-05 事故根因）
                if externals.contains(where: {
                    DisplayManager.hidpiModeCount(for: $0.id) == 0
                }) { return true }
                guard helperInstalled else { return false }
                return externals.contains {
                    TierEngine.customTierPending(displayID: $0.id, settings: settings)
                }
            }
            guard needsWork() else { exit(0) }
            // 双采样防误判：两次读数（间隔 3 秒）都有活要干，才动手
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard needsWork() else { exit(0) }

            var updated = settings
            let result = await TierEngine.maintain(settings: &updated,
                                                   helperAvailable: helperInstalled)
            settings = updated
            if result.settingsChanged { AppSettings.save(settings) }
            for message in result.messages { print(message) }
            exit(0)

        case "custom":
            // 由任意 EDID 生成"缺失档位"EDID：custom <base.bin> <缓冲宽> <缓冲高> <刷新率> [输出.bin]
            guard args.count >= 6, let base = loadEDID(args[2]),
                  let w = Int(args[3]), let h = Int(args[4]), let rr = Double(args[5]) else {
                print("用法: gen-edid custom <base.bin> <缓冲宽> <缓冲高> <刷新率> [输出.bin]")
                exit(1)
            }
            let tier = CustomTierRecord(bufferWidth: w, bufferHeight: h, refreshRate: rr)
            guard let custom = EDIDGenerator.makeCustomTierEDID(from: base, tier: tier) else {
                print("❌ 无法生成（超出带宽上限 \(EDIDGenerator.maxTierPixelClockMHz)MHz，或时序构造失败）")
                exit(1)
            }
            describe(custom)
            if args.count >= 7 {
                try? custom.data.write(to: URL(fileURLWithPath: args[6]))
                print("已写入 \(args[6])")
            }

        case "menu":
            // 打印 App 档位菜单实际会列出的条目，并核对第一列数字严格从高到低
            for display in DisplayManager.externalDisplays() {
                let modes = DisplayManager.menuModes(for: display.id)
                let all = DisplayManager.hidpiModes(for: display.id)
                let labels = modes.map { $0.menuLabel }
                let firstColumn = modes.map { $0.pointWidth }
                let monotonic = zip(firstColumn, firstColumn.dropFirst()).allSatisfy { $0 >= $1 }
                print("Display \(display.id) 序列号 \(CGDisplaySerialNumber(display.id))：菜单 \(labels.count) 项（系统共 \(all.count) 个 HiDPI 档）")
                print("  " + labels.joined(separator: ", "))
                print(monotonic ? "  [PASS] 第一列从高到低" : "  [FAIL] 第一列不是单调的")
            }

        case "candidates":
            // 列出每块外接屏当前可添加的档位（界面"添加系统没有的档位"菜单的同一份计算）
            for display in DisplayManager.externalDisplays() {
                let tiers = TierEngine.missingTierCandidates(for: display.id)
                let portrait = display.current.pointHeight > display.current.pointWidth
                let list = tiers.isEmpty ? "(无)" : tiers.map { $0.label(portrait: portrait) }.joined(separator: ", ")
                print("Display \(display.id) 序列号 \(CGDisplaySerialNumber(display.id))：\(list)")
            }

        case "agentctl":
            // 后台代理（用户级 LaunchAgent，无需密码）：agentctl <status|install|uninstall>
            guard args.count >= 3 else {
                print("用法: gen-edid agentctl <status|install|uninstall>"); exit(1)
            }
            switch args[2] {
            case "status":
                print(UnlockAgent.isEnabled ? "后台代理：已安装" : "后台代理：未安装")
            case "install":
                do { try UnlockAgent.install(); print("✅ 后台代理已安装") }
                catch { print("❌ 安装失败：\(error.localizedDescription)"); exit(1) }
            case "uninstall":
                UnlockAgent.uninstall(); print("✅ 后台代理已卸载")
            default: print("未知子命令 \(args[2])"); exit(1)
            }

        case "helper":
            // 系统助手：安装/卸载会弹系统密码框（必须脱离主线程，见 HelperClient.swift）
            guard args.count >= 3 else {
                print("用法: gen-edid helper <status|install|uninstall|ping|inject <序列号> <file.bin>|reset>")
                exit(1)
            }
            switch args[2] {
            case "status":
                print("助手注册状态：\(HelperManager.isInstalled ? "已安装" : "未安装")")
            case "install":
                do {
                    try await HelperManager.install()
                    print("✅ 系统助手已安装")
                } catch { print("❌ 安装失败：\(error.localizedDescription)"); exit(1) }
            case "uninstall":
                do {
                    try await HelperManager.uninstall()
                    print("✅ 系统助手已移除")
                } catch { print("❌ 移除失败：\(error.localizedDescription)"); exit(1) }
            case "ping-detail":
                // 打印助手应答原文（含它自报的用户号），供验收脚本核对
                let detail: String? = await HelperClient.shared.version()
                print(detail ?? "❌ 助手无应答")
                exit(detail == nil ? 1 : 0)
            case "ping":
                let ok = await HelperClient.shared.ping()
                print(ok ? "✅ 助手在线，能应答" : "❌ 助手无应答（未安装，或唤起失败）")
                exit(ok ? 0 : 1)
            case "inject":
                guard args.count >= 5, let serial = UInt32(args[3]),
                      let edid = loadEDID(args[4]) else {
                    print("用法: gen-edid helper inject <序列号> <file.bin>")
                    exit(1)
                }
                let reply = await HelperClient.shared.inject(serial: serial, edid: edid.data)
                print(reply == .ok ? "✅ 助手注入完成（目标序列号 \(serial)）"
                                   : "❌ 助手注入失败（\(reply.rawValue)）")
                exit(reply == .ok ? 0 : 1)
            case "reset":
                let reply = await HelperClient.shared.reset()
                print(reply == .ok ? "✅ 助手已还原原始身份" : "❌ 助手还原失败（\(reply.rawValue)）")
                exit(reply == .ok ? 0 : 1)
            default:
                print("未知子命令 \(args[2])")
                exit(1)
            }

        case "reset":
            print(ra_reset_edid() == 1 ? "✅ 已还原原始身份" : "❌ 还原失败")

        case "modeinject":
            // 实验命令：modeinject <mode> <file> — 用不同 mode 参数注入
            guard args.count >= 4, let mode = UInt32(args[2]),
                  let edid = loadEDID(args[3]) else {
                print("用法: gen-edid modeinject <mode> <file.bin>")
                exit(1)
            }
            let ok = edid.data.withUnsafeBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return 0 }
                return ra_inject_edid_mode(base.assumingMemoryBound(to: UInt8.self),
                                           raw.count, mode)
            }
            print(ok == 1 ? "✅ mode=\(mode) 注入完成" : "❌ mode=\(mode) 注入失败")

        case "ladder":
            guard args.count >= 3, let base = loadEDID(args[2]) else { exit(1) }
            print("== 爬梯实验：每种变体注入后统计 HiDPI 档位 ==")
            for (kind, edid) in EDIDGenerator.ladder(from: base) {
                let ok = inject(edid)
                Thread.sleep(forTimeInterval: 3.0)   // 等待重新协商
                let n = hidpiCount()
                print("\(kind.displayName): 注入\(ok ? "成功" : "失败")，HiDPI 档位 = \(n)")
            }

        default:
            print("未知命令: \(args[1])")
            exit(1)
        }
    }
}
