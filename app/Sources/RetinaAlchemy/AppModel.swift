import Foundation
import SwiftUI
import AppKit
import CoreGraphics

// MARK: - 应用状态：连接核心引擎与界面，并承担后台值守

@MainActor
final class AppModel: ObservableObject {

    /// 当前活动显示器快照
    @Published private(set) var displays: [DisplayUnit] = []
    /// 正在执行注入/还原等操作
    @Published private(set) var busy = false
    /// 面板底部的一行状态说明
    @Published private(set) var message: String?
    /// 用户设置
    @Published private(set) var settings: AppSettings
    /// 各外接屏的亮度百分比（nil = 未探测或不支持 DDC）
    @Published private(set) var brightness: [CGDirectDisplayID: Int] = [:]
    /// 后台自动解锁代理是否已安装（以 LaunchAgents 目录为准）
    @Published private(set) var agentEnabled: Bool
    /// 特权助手是否已安装（装好后才能生成"系统本来没有的档位"）
    @Published private(set) var helperInstalled: Bool
    /// 各显示器当前可添加的档位（仅助手已安装时计算）
    @Published private(set) var missingCandidates: [CGDirectDisplayID: [CustomTierRecord]] = [:]

    private(set) var hidpiCounts: [CGDirectDisplayID: Int] = [:]
    /// 各显示器"原生最高清档"（解锁时捕获；用于判断是否离开了原生档）
    private(set) var topModes: [CGDirectDisplayID: DisplayModeInfo] = [:]

    var externalDisplays: [DisplayUnit] { displays.filter { !$0.isBuiltIn } }
    var builtinDisplay: DisplayUnit? { displays.first { $0.isBuiltIn } }

    private var debouncer: Task<Void, Never>?

    init() {
        settings = AppSettings.load()
        agentEnabled = UnlockAgent.isEnabled
        helperInstalled = HelperManager.isInstalled
        L10n.language = settings.language ?? .system

        // 显示器插拔/唤醒/档位变化 → 防抖后自动值守
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.debouncedDisplayChange()
            }
        }

        // 启动 3 秒后先检查一次（覆盖"登录时已插线、无重连通知"的场景）
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self.handleDisplayChange()
        }
    }

    // MARK: 扫描

    /// 重新扫描显示器与 HiDPI 解锁状态（纯只读，随时可调）
    func refresh() {
        displays = DisplayManager.activeDisplays()
        var counts: [CGDirectDisplayID: Int] = [:]
        for display in displays {
            counts[display.id] = DisplayManager.hidpiModeCount(for: display.id)
        }
        hidpiCounts = counts
        captureTopModesIfNeeded()
        missingCandidates = helperInstalled
            ? Dictionary(uniqueKeysWithValues: externalDisplays.compactMap { display in
                let tiers = TierEngine.missingTierCandidates(for: display.id)
                return tiers.isEmpty ? nil : (display.id, tiers)
            })
            : [:]
        pollBrightness()
    }

    /// 用户在"添加档位"菜单里选中、等待确认的档位（非 nil = 显示确认框）。
    /// 直接 swiftc 编译用不了 @State 宏，界面状态统一放在这里。
    @Published var pendingTier: (displayID: CGDirectDisplayID, tier: CustomTierRecord)?

    /// 某显示器用户添加过的"系统本来没有的档位"
    func customTier(for display: DisplayUnit) -> CustomTierRecord? {
        settings.customTiers?[DisplayManager.identityKey(for: display.id)]
    }

    /// 添加过的档位此刻是否在系统档位表里（重启/重插后系统会忘了它）
    func customTierActive(_ tier: CustomTierRecord, for display: DisplayUnit) -> Bool {
        DisplayManager.allModes(for: display.id).contains { tier.matches($0) }
    }

    /// 首次见到某显示器解锁状态时，记下它的原生最高清档（像素面积最大者）。
    /// DCP 的档位表会随当前档位重新锚定，离开原生档后原生档从表中消失——
    /// 这个快照让界面能如实告诉用户"回最高清需要重插一次线"。
    private func captureTopModesIfNeeded() {
        for display in displays where hidpiCounts[display.id] ?? 0 > 0 {
            guard topModes[display.id] == nil else { continue }
            let modes = DisplayManager.hidpiModes(for: display.id)
            if let top = modes.max(by: {
                $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight
            }) {
                topModes[display.id] = top
            }
        }
    }

    /// 原生最高清档是否仍在当前档位表中（离开原生档后它会消失）
    func nativeModeAvailable(on display: DisplayUnit) -> Bool {
        guard let top = topModes[display.id] else { return true }
        return DisplayManager.hidpiModes(for: display.id).contains { $0.matches(top) }
    }

    /// 某显示器是否已记住档位偏好
    func preference(for display: DisplayUnit) -> PreferredModeRecord? {
        settings.displayPreferences[DisplayManager.identityKey(for: display.id)]
    }

    // MARK: 后台值守（开机自动重注入）

    private func debouncedDisplayChange() {
        debouncer?.cancel()
        debouncer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self.handleDisplayChange()
        }
    }

    /// 异步探测各外接屏的 DDC 亮度（探测一次后缓存；失败 = 不支持）
    private func pollBrightness() {
        for display in externalDisplays where brightness[display.id] == nil {
            let id = display.id
            Task { @MainActor in
                let value = await BrightnessControl.read(for: id)
                brightness[id] = value   // nil 也记录：表示该屏不支持，避免反复探测
            }
        }
    }

    /// 设置亮度（滑条拖动时调用；300ms 节流防止 DDC 写入过频）
    func setBrightness(_ display: DisplayUnit, _ percent: Int) {
        brightness[display.id] = percent
        let key = DisplayManager.identityKey(for: display.id)
        if settings.rememberBrightness {
            settings.displayBrightness[key] = percent
            AppSettings.save(settings)
        }
        brightnessTask?.cancel()
        brightnessTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let pct = brightness[display.id] ?? percent
            let ok = await BrightnessControl.write(pct, for: display.id)
            if !ok { message = L10n.tr("亮度写入失败（该屏可能不支持 DDC）。",
                                       "Brightness write failed (DDC may be unsupported).") }
        }
    }

    /// 唤醒/重连后恢复记住的亮度（等显示器就绪后异步执行）
    private func applyRememberedBrightness() {
        guard settings.rememberBrightness, !busy else { return }
        for display in externalDisplays {
            let key = DisplayManager.identityKey(for: display.id)
            guard let saved = settings.displayBrightness[key] else { continue }
            let id = display.id
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard brightness[id] != nil else { return }   // 未探测过（不支持 DDC）跳过
                _ = await BrightnessControl.write(saved, for: id)
                brightness[id] = saved
            }
        }
    }

    private var brightnessTask: Task<Void, Never>?

    private func handleDisplayChange() {
        refresh()
        syncPreferencesToReality()
        applyRememberedBrightness()
        for display in externalDisplays where (hidpiCounts[display.id] ?? 0) > 0 {
            let modes = DisplayManager.allModes(for: display.id)
            // 缺失档位提示：用户添加过的档位不在表里（重启/重插后系统忘了它）。
            // 助手已装则由下面的自动值守恢复，不必提示。
            if let tier = customTier(for: display), !modes.contains(where: { tier.matches($0) }) {
                if !helperInstalled {
                    let name = tier.label(portrait: display.current.pointHeight > display.current.pointWidth)
                    message = L10n.tr(
                        "档位 \(name) 是你添加的，重启后需要「系统助手」来恢复——在下方设置里勾选（输一次开机密码）。",
                        "Mode \(name) was added by you and needs the “System helper” after a restart — tick it in Settings (one password prompt).")
                }
                break
            }
            // 塌缩状态提示：HiDPI 档位在，但用户记住的档位不在表里
            //（离开原生档后档位表重建所致）——如实告知，重插即愈
            if let pref = preference(for: display),
               !modes.contains(where: { $0.matches(pref.asDisplayModeInfo) }) {
                message = L10n.tr(
                    "你记住的档位暂不在系统档位表中（macOS 重建了档位表）。重新插拔一次视频线即可恢复，届时会自动应用。",
                    "Your remembered mode isn't in the system mode table right now (macOS rebuilt it). Re-plug the cable once to restore — it will be applied automatically.")
                break
            }
        }
        guard settings.autoUnlock, !busy else { return }
        // 找还没解锁的屏，或有缺失档位等着恢复的屏。
        // 唤醒/重协商防抖：刚唤醒时档位表会短暂残缺（<10 档），单次读数会
        // 误判"未解锁"→ 注入 → 落回默认档（2026-12-05 睡眠改档事故根因）。
        // 因此 3 秒后复检，状态没变才动手。
        guard hasWork() else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, !self.busy else { return }
            self.refresh()
            guard self.hasWork() else { return }
            self.autoMaintain()
        }
    }

    /// 当前是否有屏需要处理：未解锁的，或有缺失档位待恢复（助手已装）
    private func hasWork() -> Bool {
        if externalDisplays.contains(where: { (hidpiCounts[$0.id] ?? 0) == 0 }) {
            return true
        }
        guard helperInstalled else { return false }
        return externalDisplays.contains {
            TierEngine.customTierPending(displayID: $0.id, settings: settings)
        }
    }

    /// 自动值守：解锁 → 恢复缺失档位 → 回档（引擎统一处理，结果程序核对）
    private func autoMaintain() {
        let pendingTier = externalDisplays.contains {
            TierEngine.customTierPending(displayID: $0.id, settings: settings)
        }
        runTask(named: pendingTier
            ? L10n.tr("正在恢复你添加的档位（屏幕可能黑一下，约 10 秒）…",
                      "Restoring your added mode (the screen may blink for ~10 s)…")
            : L10n.tr("检测到未解锁的外接屏，正在自动解锁 HiDPI…",
                      "Unlocked display detected — enabling HiDPI automatically…")) {
            try await self.performMaintain()
        } completion: { result in
            switch result {
            case .success(let messages):
                if let last = messages.last { self.message = last }
            case .failure(let error):
                self.message = "❌ \(error.localizedDescription)"
            }
        }
    }

    /// 跑一遍值守引擎，并把被引擎改动的设置落盘
    private func performMaintain() async throws -> [String] {
        var updated = settings
        let result = await TierEngine.maintain(settings: &updated,
                                               helperAvailable: helperInstalled)
        if result.settingsChanged {
            settings = updated
            AppSettings.save(settings)
        }
        helperInstalled = HelperManager.isInstalled
        return result.messages
    }

    /// 记忆同步：用户在系统设置里手动换档时，我们的记忆会过时并与用户选择
    /// 打架（重连时抢回旧档）。以现实为准——显示器健康解锁时，把记忆同步
    /// 为当前实际档位（首次见到的屏也记录），使"记住的"永远等于"在用的"。
    private func syncPreferencesToReality() {
        guard !busy else { return }
        var changed = false
        for display in externalDisplays {
            guard (hidpiCounts[display.id] ?? 0) >= TierEngine.minUnlockedCount else { continue }   // 未解锁/塌缩不动
            // 用户添加的档位暂时不在表里（等助手恢复）：此刻的"现实"不是用户的
            // 本意，不能拿它覆盖记忆——否则重启一次就把想用的档位忘了
            if let tier = customTier(for: display), !customTierActive(tier, for: display) { continue }
            let current = display.current
            guard current.isHiDPI else { continue }
            let key = DisplayManager.identityKey(for: display.id)
            let pref = settings.displayPreferences[key]
            if let pref, pref.asDisplayModeInfo.matches(current) { continue }
            settings.displayPreferences[key] = PreferredModeRecord(from: current)
            changed = true
        }
        if changed { AppSettings.save(settings) }
    }

    /// 手动解锁按钮
    func unlockHiDPI(for display: DisplayUnit) {
        runTask(named: L10n.tr("正在解锁 HiDPI…", "Enabling HiDPI…")) {
            try await self.performMaintain()
        } completion: { result in
            switch result {
            case .success(let messages):
                if let last = messages.last { self.message = last }
            case .failure(let error):
                self.message = "❌ \(error.localizedDescription)"
            }
        }
    }

    /// 还原显示器原始身份（撤销虚拟 EDID，一切回到系统默认）
    func restoreIdentity() {
        runTask(named: L10n.tr("正在还原显示器身份…", "Restoring original display identity…")) {
            try EDIDInjector.resetAll()
            // 缺失档位是助手（root）注入的，还原也请它做一遍，两套都还原才干净
            if self.helperInstalled { _ = await HelperClient.shared.reset() }
            try await Task.sleep(nanoseconds: 1_200_000_000)
        } completion: { result in
            switch result {
            case .success:
                self.message = L10n.tr("已还原显示器原始身份（改动只在内存中，重启同样会还原）。",
                                       "Original display identity restored (in-memory only; a reboot does the same).")
            case .failure(let error):
                self.message = "❌ \(error.localizedDescription)"
            }
        }
    }

    /// 切换清晰度档位（会话级生效；持久化由我们自己的档位记忆负责）。
    /// 重要教训：虚拟 EDID 的档位**不能**交给系统偏好持久保存（kCGConfigurePermanently）
    /// ——重新协商后 WindowServer 会把保存的高分档错认成 1x 重放（字体骤缩成
    /// "4K 微缩"）。所以我们只做会话级切换，重连后的恢复由档位记忆完成。
    /// 另外：离开原生最高清档几秒后档位表会重新锚定，原生档从表中消失。
    func apply(mode: DisplayModeInfo, on display: DisplayUnit) {
        let leavingNative = nativeModeAvailable(on: display)
            && topModes[display.id]?.matches(mode) == false
        runTask(named: L10n.tr("正在切换到 \(mode.pointWidth)×\(mode.pointHeight)…",
                               "Switching to \(mode.pointWidth)×\(mode.pointHeight)…")) {
            guard DisplayManager.hidpiModes(for: display.id).contains(where: { $0.matches(mode) })
            else { throw SwitchError.notAvailable }

            let ok = DisplayManager.switchTo(mode, on: display.id, permanent: false)
            guard ok else { throw SwitchError.failed }

            // 切换后验证：API 成功不代表画面真的变了（DCP 会异步重建档位表）
            try await Task.sleep(nanoseconds: 1_200_000_000)
            self.refresh()
            guard let now = self.displays.first(where: { $0.id == display.id }),
                  now.current.matches(mode)
            else { throw SwitchError.notConfirmed }
        } completion: { result in
            switch result {
            case .success:
                let key = DisplayManager.identityKey(for: display.id)
                self.settings.displayPreferences[key] = PreferredModeRecord(from: mode)
                AppSettings.save(self.settings)
                if leavingNative {
                    self.message = L10n.tr(
                        "已切换并记住。提示：要回到原生最高清档，需要重新插拔一次视频线或重启（macOS 限制），届时会自动恢复。",
                        "Switched and remembered. Note: returning to the native top mode needs a cable re-plug or reboot (macOS limitation); it will be restored automatically then.")
                } else {
                    self.message = L10n.tr("已切换，并记住了这块屏的档位（重连 / 重启后自动恢复）。",
                                           "Switched and remembered (restored automatically after re-plug / reboot).")
                }
            case .failure(let error):
                self.message = "❌ \(error.localizedDescription)"
            }
        }
    }

    /// 清除某块屏的档位记忆
    func clearPreference(for display: DisplayUnit) {
        let key = DisplayManager.identityKey(for: display.id)
        settings.displayPreferences.removeValue(forKey: key)
        AppSettings.save(settings)
        message = L10n.tr("已清除这块屏的档位记忆。", "Cleared the saved mode for this display.")
    }

    // MARK: 设置

    func setAutoUnlock(_ on: Bool) {
        settings.autoUnlock = on
        AppSettings.save(settings)
        message = on
            ? L10n.tr("已开启自动解锁：新接入的未解锁外接屏会被自动处理。",
                      "Auto-enable is on: newly connected locked displays will be handled automatically.")
            : L10n.tr("已关闭自动解锁，需要手动点「解锁 HiDPI」。",
                      "Auto-enable is off; use the manual Enable HiDPI button.")
    }

    /// 后台代理开关：安装后 GUI 关闭也持续自动解锁（LaunchAgent 每 60 秒
    /// 拉起一次单次运行的代理程序，无事可做时瞬间退出）
    func setAgent(_ on: Bool) {
        do {
            if on { try UnlockAgent.install() } else { UnlockAgent.uninstall() }
            agentEnabled = UnlockAgent.isEnabled
            message = on
                ? L10n.tr("✅ 后台代理已安装：关闭本界面后自动解锁依然生效。",
                          "✅ Background agent installed: auto-enable keeps working with this window closed.")
                : L10n.tr("已卸载后台代理。", "Background agent uninstalled.")
        } catch {
            agentEnabled = UnlockAgent.isEnabled
            message = "❌ \(L10n.tr("代理安装失败", "Agent install failed")): \(error.localizedDescription)"
        }
    }

    // MARK: 缺失档位（系统本来没有的档位）

    /// 添加一个系统没有的档位：记下来 → 请助手注入 → 核对出现 → 切过去并记住
    func addCustomTier(_ tier: CustomTierRecord, for display: DisplayUnit) {
        let key = DisplayManager.identityKey(for: display.id)
        let serial = UInt32(CGDisplaySerialNumber(display.id))
        if settings.customTiers == nil { settings.customTiers = [:] }
        settings.customTiers?[key] = tier
        AppSettings.save(settings)
        let name = tier.label(portrait: display.current.pointHeight > display.current.pointWidth)
        runTask(named: L10n.tr("正在添加档位 \(name)（屏幕会黑一下，约 10 秒）…",
                               "Adding mode \(name) (the screen will blink for ~10 s)…")) {
            try await self.performMaintain()
        } completion: { result in
            if case .success(let messages) = result, let last = messages.last {
                self.message = last
            }
            // 档位已出现且用户没撤销 → 切过去。另起任务：等本轮值守收尾
            //（busy 复位）后再切，否则会被"上一步还在处理"挡住
            Task { @MainActor in
                guard self.settings.customTiers?[key] != nil,
                      let id = DisplayManager.displayID(forSerial: serial),
                      let mode = DisplayManager.allModes(for: id).first(where: { tier.matches($0) }),
                      let unit = self.displays.first(where: { $0.id == id })
                else { return }
                self.apply(mode: mode, on: unit)
            }
        }
    }

    /// 移除一个添加过的档位（重新插线/重启后档位表回到系统默认）
    func removeCustomTier(for display: DisplayUnit) {
        let key = DisplayManager.identityKey(for: display.id)
        guard let tier = settings.customTiers?[key] else { return }
        settings.customTiers?[key] = nil
        // 记住的正是这一档：连带清掉记忆，免得留下一个再也回不去的目标
        if let pref = settings.displayPreferences[key],
           [pref.pixelWidth, pref.pixelHeight].sorted() == [tier.bufferWidth, tier.bufferHeight].sorted() {
            settings.displayPreferences[key] = nil
        }
        AppSettings.save(settings)
        refresh()
        message = L10n.tr(
            "已移除档位 \(tier.label(portrait: false))。重新插拔视频线或重启后，档位表回到系统默认。",
            "Removed mode \(tier.label(portrait: false)). Re-plug the cable or restart to return to the system's default mode table.")
    }

    // MARK: 系统助手（代为注入，生成系统没有的档位）

    /// 安装/移除系统助手。会弹系统密码框——密码交给 macOS，我们不接触。
    func setHelper(_ on: Bool) {
        guard !busy else { return }
        busy = true
        message = on
            ? L10n.tr("请在系统弹出的窗口里输入开机密码（只此一次）…",
                      "Enter your password in the system dialog (one time only)…")
            : L10n.tr("请在系统弹出的窗口里输入开机密码（用于移除系统助手）…",
                      "Enter your password in the system dialog (to remove the helper)…")
        Task {
            defer { busy = false }
            do {
                if on {
                    try await HelperManager.install()
                    // 助手装好后顺带装后台代理：重启后不用打开 App 也能自动恢复档位
                    if !UnlockAgent.isEnabled { try UnlockAgent.install() }
                    agentEnabled = UnlockAgent.isEnabled
                } else {
                    try await HelperManager.uninstall()
                }
                helperInstalled = HelperManager.isInstalled
                message = on
                    ? L10n.tr("✅ 系统助手已安装：可以添加系统没有的档位了，重启/重插后自动恢复。",
                              "✅ System helper installed: modes the system lacks can now be added, and are restored after restart/re-plug.")
                    : L10n.tr("已移除系统助手（后台代理保留，普通的自动解锁不受影响）。",
                              "System helper removed (the background agent stays; regular auto-enable is unaffected).")
                refresh()
                // 另起任务：等本轮收尾（busy 复位）后再开始值守
                if on, hasWork() { Task { @MainActor in self.autoMaintain() } }
            } catch {
                helperInstalled = HelperManager.isInstalled
                message = on
                    ? L10n.tr("系统助手没有装上（已取消或被系统拒绝）。其他功能照常，只是暂时无法添加系统没有的档位。",
                              "The system helper wasn't installed (cancelled or refused). Everything else still works; adding modes the system lacks is unavailable for now.")
                    : "❌ \(L10n.tr("移除系统助手失败", "Removing the helper failed")): \(error.localizedDescription)"
            }
        }
    }

    // MARK: 自检并修复（程序化检测，不靠人眼）

    /// 逐台外接屏体检：连接/解锁/当前档 HiDPI/原生顶档在表。
    /// 发现问题自动走修复爬梯，复检后输出报告。
    func selfCheckAndRepair() {
        runTask(named: L10n.tr("正在自检…", "Running self-check…")) {
            var lines = try await self.auditPass()
            if lines.contains(where: { $0.hasPrefix("⚠️") || $0.hasPrefix("❌") }) {
                lines.append(L10n.tr("—— 发现问题，自动修复中…", "—— Issues found, repairing…"))
                // 解锁 → 恢复缺失档位 → 回档（引擎统一处理）
                _ = try await self.performMaintain()
                lines = try await self.auditPass()
                lines.append(L10n.tr("—— 修复完成", "—— Repair finished"))
            }
            return lines.joined(separator: "\n")
        } completion: { result in
            switch result {
            case .success(let report):
                self.message = report
            case .failure(let error):
                self.message = "❌ \(error.localizedDescription)"
            }
        }
    }

    /// 单轮体检，返回逐行报告（⚠️/❌ 开头的行代表需要修复）
    private func auditPass() async throws -> [String] {
        refresh()
        guard !externalDisplays.isEmpty else {
            return [L10n.tr("未检测到外接显示器（正常：只在内建屏工作）",
                            "No external display (normal when working on the built-in screen only)")]
        }
        var lines: [String] = []
        for display in externalDisplays {
            let count = hidpiCounts[display.id] ?? 0
            if count < TierEngine.minUnlockedCount {
                lines.append("❌ \(L10n.tr("未解锁", "Locked")): \(display.roleDescription)（\(count) 档）")
                continue
            }
            lines.append("✅ \(display.roleDescription)：HiDPI \(L10n.tr("已解锁", "enabled"))（\(count) 档）")
            if let current = displays.first(where: { $0.id == display.id }), !current.isHiDPICurrent {
                lines.append("⚠️ \(L10n.tr("当前档位是 1x 粗糙档", "Current mode is 1x (coarse)"))")
            }
            if !nativeModeAvailable(on: display) {
                lines.append("⚠️ \(L10n.tr("原生顶档缺失（档位表塌缩）", "Native top mode missing (table collapsed)"))")
            }
        }
        return lines
    }

    func setRememberBrightness(_ on: Bool) {
        settings.rememberBrightness = on
        AppSettings.save(settings)
        message = on
            ? L10n.tr("将记住各外接屏的亮度并在唤醒/重连后自动恢复。",
                      "Brightness will be remembered and restored on wake/reconnect.")
            : L10n.tr("不再自动恢复外接屏亮度。", "Brightness auto-restore disabled.")
    }

    func setLanguage(_ language: AppLanguage) {
        settings.language = language == .system ? nil : language
        AppSettings.save(settings)
        L10n.language = language
        message = L10n.tr("界面语言已切换。", "Interface language switched.")
    }

    // MARK: 通用执行器

    private func runTask<T>(named name: String,
                            work: @escaping () async throws -> T,
                            completion: @escaping (Result<T, Error>) -> Void) {
        guard !busy else {
            message = L10n.tr("上一步还在处理，请稍候一两秒再操作。",
                              "Still working on the previous step — try again in a second.")
            return
        }
        busy = true
        message = name
        Task {
            defer { busy = false }
            do {
                let value = try await work()
                refresh()
                completion(.success(value))
            } catch {
                refresh()
                completion(.failure(error))
            }
        }
    }
}

/// 档位切换失败
private enum SwitchError: LocalizedError {
    case failed            // API 层失败
    case notAvailable      // 目标档位不在当前档位表中（离开原生档后被 DCP 摘除）
    case notConfirmed      // API 成功但画面未落在目标档

    var errorDescription: String? {
        switch self {
        case .failed:
            return L10n.tr("切换未生效，已保持原档。", "Switch didn't take effect; original mode kept.")
        case .notAvailable:
            return L10n.tr("该档位当前不在系统档位表中——离开原生最高清档后，macOS 会摘除它。",
                           "That mode is no longer in the system mode table — macOS removes it after you leave the native top mode.")
        case .notConfirmed:
            return L10n.tr("系统接受了切换，但画面未确认落位，已保持原档。",
                           "System accepted the switch but the new mode wasn't confirmed; original mode kept.")
        }
    }
}
