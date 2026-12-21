import Foundation
import CoreGraphics

// MARK: - 值守引擎（App 与后台代理共用同一套流程）
//
// 负责让每块外接屏落到"用户想要的状态"，分三层，逐层递进：
//   ① 解锁     普通身份注入显示器自身 EDID → 系统给出 HiDPI 档位
//   ② 缺失档位 用户添加过"系统本来没有的档位"而它不在档位表里 →
//               请特权助手（root）注入，重建档位表
//   ③ 回档     把屏幕切回用户记住的档位
// 任何一层失败都不会让后面的层把事情弄得更糟；所有结果都用程序核对，
// 不靠人眼。

struct MaintainResult {
    /// 给用户看的消息（可能为空 = 无事发生）
    var messages: [String] = []
    /// 设置被改动过（调用方负责保存）
    var settingsChanged = false
}

enum TierEngine {

    /// HiDPI 档位数达到这个值才算"健康解锁"（残缺的档位表远低于此）。
    /// 注意"未解锁"的判定一律用 `== 0`：唤醒瞬间档位表短暂残缺（几档）
    /// 不算未解锁，否则会触发多余的注入（2026-12-05 睡眠改档事故的教训）。
    static let minUnlockedCount = 10

    /// 这块屏是否有"缺失档位"等着恢复（记过档、助手可用、但档不在表里）
    static func customTierPending(displayID: CGDirectDisplayID,
                                  settings: AppSettings) -> Bool {
        let key = DisplayManager.identityKey(for: displayID)
        guard let tier = settings.customTiers?[key] else { return false }
        return !DisplayManager.allModes(for: displayID).contains { tier.matches($0) }
    }

    /// 统一值守：对每块外接屏走完 解锁 → 缺失档位 → 回档 三层。
    /// - helperAvailable: 特权助手是否已安装（未安装则跳过第 ② 层，界面另有提示）
    static func maintain(settings: inout AppSettings,
                         helperAvailable: Bool) async -> MaintainResult {
        var result = MaintainResult()
        // 睡眠中的显示器不动手：唤醒重协商时档位表短暂残缺，容易误判
        let displays = DisplayManager.externalDisplays().filter {
            CGDisplayIsAsleep($0.id) == 0
        }

        for display in displays {
            let key = DisplayManager.identityKey(for: display.id)
            let serial = UInt32(CGDisplaySerialNumber(display.id))

            // ① 解锁
            if DisplayManager.hidpiModeCount(for: display.id) == 0 {
                let outcome = await unlock(displayID: display.id)
                if let kind = outcome.kind {
                    if settings.edidVariants == nil { settings.edidVariants = [:] }
                    settings.edidVariants?[key] = kind.rawValue
                    result.settingsChanged = true
                }
                result.messages.append(outcome.message)
                guard outcome.kind != nil else { continue }
            }

            // ② 缺失档位
            guard let tier = settings.customTiers?[key] else { continue }
            // 显示器的临时编号在重协商后可能变化，按序列号重新定位
            let currentID = DisplayManager.displayID(forSerial: serial) ?? display.id
            guard !DisplayManager.allModes(for: currentID).contains(where: { tier.matches($0) })
            else { continue }
            guard helperAvailable else { continue }
            let tierOutcome = await applyCustomTier(tier, displayID: currentID, serial: serial)
            result.messages.append(tierOutcome.message)
            if tierOutcome.failed {
                // 这个档位这块屏做不出来 → 撤掉记录，免得每次插线都白试一遍
                settings.customTiers?[key] = nil
                result.settingsChanged = true
            }
        }

        // ③ 回档
        await restorePreferredModes(settings: settings)

        return result
    }

    // MARK: ① 解锁

    struct UnlockOutcome {
        var kind: EDIDGenerator.VariantKind?   // nil = 全部失败
        var message: String
    }

    /// 解锁爬梯：备份 → 依次注入 EDID 变体（优先上一次成功的）→
    /// 每步等待重新协商并统计 HiDPI 档位。
    /// 防退化要点：每次注入后多次采样档位数，避免把"协商尚未完成"
    /// 误判为"变体失败"而滑向更差的变体。
    static func unlock(displayID: CGDirectDisplayID) async -> UnlockOutcome {
        guard let baseData = try? EDIDInjector.copyEDID(for: displayID),
              let base = EDID(data: baseData) else {
            return UnlockOutcome(kind: nil, message: "❌ \(EDIDInjector.InjectorError.cannotReadEDID.localizedDescription)")
        }
        _ = try? EDIDInjector.backup(baseData)   // 备份失败不阻塞

        // 只用四个"不碰时序"的安全变体；v2 的时序改写变体仅供实验，不进爬梯
        let safeKinds: [EDIDGenerator.VariantKind] = [.original, .purified, .minimal, .reidentified]
        for kind in safeKinds {
            guard let variant = EDIDGenerator.make(kind, from: base) else { continue }
            do {
                try EDIDInjector.inject(variant.data, for: displayID)
            } catch {
                continue
            }
            // 原始 EDID 给更长的协商确认窗口，防止把"还没协商完"误判为失败
            guard await sampleCountAfterRenegotiation(generous: kind == .original,
                                                      on: displayID) > 0 else { continue }
            if kind == .original {
                return UnlockOutcome(kind: kind, message: L10n.tr(
                    "✅ HiDPI 已解锁（注入显示器自身 EDID）。",
                    "✅ HiDPI enabled (display's own EDID injected)."))
            }
            return UnlockOutcome(kind: kind, message: L10n.tr(
                "✅ HiDPI 已解锁（使用\(kind.displayName)）。",
                "✅ HiDPI enabled (via \(kind.displayName))."))
        }
        return UnlockOutcome(kind: nil, message: "❌ " + L10n.tr(
            "尝试了全部 EDID 变体仍无法解锁——这台显示器可能暂不支持自动解锁。",
            "Tried every EDID variant without success — this display may not be supported yet."))
    }

    /// 注入后等待重新协商并采样目标屏的 HiDPI 档位数（取最大值）。
    /// generous = 原始 EDID 用长窗口（3s/5s/2s 三次采样，共约 10 秒）
    static func sampleCountAfterRenegotiation(generous: Bool = false,
                                              on displayID: CGDirectDisplayID) async -> Int {
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        var best = DisplayManager.hidpiModeCount(for: displayID)
        let waits: [UInt64] = generous ? [5_000_000_000, 2_000_000_000] : [1_500_000_000]
        for wait in waits {
            guard best == 0 else { break }
            try? await Task.sleep(nanoseconds: wait)
            best = max(best, DisplayManager.hidpiModeCount(for: displayID))
        }
        return best
    }

    // MARK: ② 缺失档位

    struct TierOutcome {
        var message: String
        var failed = false
    }

    /// 请特权助手注入，重建档位表，使目标档位出现。
    /// failed = 这个档位在这块屏上做不出来（调用方应撤掉记录）。
    static func applyCustomTier(_ tier: CustomTierRecord,
                                displayID: CGDirectDisplayID,
                                serial: UInt32) async -> TierOutcome {
        let name = tier.label(portrait: false)
        guard let baseData = try? EDIDInjector.copyEDID(for: displayID),
              let base = EDID(data: baseData),
              let custom = EDIDGenerator.makeCustomTierEDID(from: base, tier: tier) else {
            return TierOutcome(message: "❌ " + L10n.tr(
                "无法为档位 \(name) 准备数据（读不到显示器身份，或该档位超出带宽上限）。",
                "Couldn't prepare mode \(name) (EDID unreadable, or the mode exceeds the bandwidth limit)."),
                failed: true)
        }
        // 显示器身上已经是这份 EDID、档位却不在表里 = 档位表塌缩（macOS 重建
        // 了档位表），再注一遍也不会变。这不能算"档位做不出来"，否则会把用户
        // 的记录误删——如实提示，重插一次视频线即恢复。
        if baseData == custom.data {
            return TierOutcome(message: L10n.tr(
                "档位 \(name) 暂不在系统档位表中（macOS 重建了档位表）。重新插拔一次视频线，会自动恢复。",
                "Mode \(name) isn't in the system mode table right now (macOS rebuilt it). Re-plug the cable once and it is restored automatically."))
        }
        let reply = await HelperClient.shared.inject(serial: serial, edid: custom.data)
        switch reply {
        case .ok:
            break
        case .rejected:
            return TierOutcome(message: "❌ " + L10n.tr(
                "系统助手拒绝了这次请求（\(name)）。",
                "The helper rejected this request (\(name))."), failed: true)
        case .failed, .unreachable:
            // 多半是助手没在岗/显示器正在重协商：不算失败，下次再试
            return TierOutcome(message: L10n.tr(
                "缺失档位 \(name) 这次没做成，稍后会再试。",
                "Mode \(name) wasn't restored this time — will retry later."), failed: false)
        }

        // 注入后档位表要重建，等它稳定并核对目标档位确实出现
        for delay in [3.0, 3.0, 4.0] {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if let id = DisplayManager.displayID(forSerial: serial),
               DisplayManager.allModes(for: id).contains(where: { tier.matches($0) }) {
                return TierOutcome(message: "✅ " + L10n.tr(
                    "已恢复缺失档位 \(name)。",
                    "Restored the added mode \(name)."))
            }
        }
        return TierOutcome(message: "❌ " + L10n.tr(
            "系统没有生成档位 \(name)——已撤掉这个档位，重新插拔视频线后回到原状。",
            "The system didn't create mode \(name) — it has been withdrawn; re-plug the cable to return to the previous state."),
            failed: true)
    }

    // MARK: ③ 回档

    /// 把每块已记住偏好的显示器恢复到记住的档位
    static func restorePreferredModes(settings: AppSettings) async {
        for display in DisplayManager.externalDisplays() {
            let key = DisplayManager.identityKey(for: display.id)
            guard let record = settings.displayPreferences[key] else { continue }
            let target = record.asDisplayModeInfo
            if display.current.matches(target) { continue }   // 已经在目标档位
            // 目标档不在表中（如 DCP 尚未重建完）就跳过，下次重连再试
            guard DisplayManager.hidpiModes(for: display.id).contains(where: { $0.matches(target) })
            else { continue }
            _ = DisplayManager.switchTo(target, on: display.id, permanent: false)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    // MARK: 候选档位

    /// 这块屏当前可以添加的档位（界面"添加系统没有的档位"菜单的数据源）。
    /// 读不到显示器身份时返回空。
    static func missingTierCandidates(for displayID: CGDirectDisplayID) -> [CustomTierRecord] {
        guard let data = try? EDIDInjector.copyEDID(for: displayID),
              let edid = EDID(data: data) else { return [] }
        return EDIDGenerator.missingTierCandidates(
            panelNativeSize: edid.panelNativeSize,
            existing: DisplayManager.allModes(for: displayID),
            refreshRate: DisplayManager.activeDisplays().first { $0.id == displayID }?.current.refreshRate ?? 60)
    }
}
