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

    private(set) var hidpiCounts: [CGDirectDisplayID: Int] = [:]
    /// 各显示器"原生最高清档"（解锁时捕获；用于判断是否离开了原生档）
    private(set) var topModes: [CGDirectDisplayID: DisplayModeInfo] = [:]

    var externalDisplays: [DisplayUnit] { displays.filter { !$0.isBuiltIn } }
    var builtinDisplay: DisplayUnit? { displays.first { $0.isBuiltIn } }

    private var debouncer: Task<Void, Never>?

    init() {
        settings = AppSettings.load()
        agentEnabled = UnlockAgent.isEnabled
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
        pollBrightness()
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
        // 塌缩状态提示：HiDPI 档位在，但用户记住的档位不在表里
        //（离开原生档后档位表重建所致）——如实告知，重插即愈
        for display in externalDisplays where hidpiCounts[display.id] ?? 0 > 0 {
            if let pref = preference(for: display),
               !DisplayManager.hidpiModes(for: display.id).contains(where: { $0.matches(pref.asDisplayModeInfo) }) {
                message = L10n.tr(
                    "你记住的档位暂不在系统档位表中（macOS 重建了档位表）。重新插拔一次视频线即可恢复，届时会自动应用。",
                    "Your remembered mode isn't in the system mode table right now (macOS rebuilt it). Re-plug the cable once to restore — it will be applied automatically.")
                break
            }
        }
        guard settings.autoUnlock, !busy else { return }
        // 找第一块还没解锁的外接屏。
        // 唤醒/重协商防抖：刚唤醒时档位表会短暂残缺（<10 档），单次读数会
        // 误判"未解锁"→ 注入 → 落回默认档（2026-12-05 睡眠改档事故根因）。
        // 因此 3 秒后复检，仍处锁定态才注入。
        let hasLockedDisplay = externalDisplays.contains(where: { (hidpiCounts[$0.id] ?? 0) == 0 })
        if hasLockedDisplay {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, !self.busy else { return }
                self.refresh()
                guard let stillLocked = self.externalDisplays.first(where: {
                    (self.hidpiCounts[$0.id] ?? 0) == 0
                }) else { return }
                self.autoUnlock(stillLocked)
            }
        }
    }

    /// 记忆同步：用户在系统设置里手动换档时，我们的记忆会过时并与用户选择
    /// 打架（重连时抢回旧档）。以现实为准——显示器健康解锁时，把记忆同步
    /// 为当前实际档位（首次见到的屏也记录），使"记住的"永远等于"在用的"。
    private func syncPreferencesToReality() {
        guard !busy else { return }
        var changed = false
        for display in externalDisplays {
            guard (hidpiCounts[display.id] ?? 0) >= 10 else { continue }   // 未解锁/塌缩不动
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

    /// 自动解锁：EDID 爬梯（原始 → 变体），恢复记住的档位
    private func autoUnlock(_ display: DisplayUnit) {
        runTask(named: L10n.tr("检测到未解锁的外接屏，正在自动解锁 HiDPI…",
                               "Unlocked display detected — enabling HiDPI automatically…")) {
            try await self.performUnlock(for: display)
        } completion: { result in
            switch result {
            case .success(let detail):
                self.message = detail
            case .failure(let error):
                self.message = "❌ \(L10n.tr("自动解锁失败", "Auto-enable failed")): \(error.localizedDescription)"
            }
        }
    }

    /// 把每块已记住偏好的显示器恢复到记住的档位
    private func restorePreferredModes() async {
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
            refresh()
        }
    }

    // MARK: 解锁核心（手动与自动共用）

    /// 外接屏当前的 HiDPI 档位总数（0 = 未解锁）
    private func currentExternalHidpiCount() -> Int {
        DisplayManager.externalDisplays().first
            .map { DisplayManager.hidpiModeCount(for: $0.id) } ?? 0
    }

    /// 解锁爬梯：备份 → 依次注入 EDID 变体（优先上一次成功的）→
    /// 每步等待重新协商并统计 HiDPI 档位 → 成功即恢复偏好。
    /// 防退化要点：每次注入后双采样档位数（3s 与 4.5s），避免把
    /// "协商尚未完成"误判为"变体失败"而滑向更差的变体。
    /// 返回给用户看的成功消息。
    private func performUnlock(for display: DisplayUnit) async throws -> String {
        let baseData = try EDIDInjector.copyEDID(for: display.id)
        _ = try? EDIDInjector.backup(baseData)   // 备份失败不阻塞
        guard let base = EDID(data: baseData) else {
            throw EDIDInjector.InjectorError.cannotReadEDID
        }

        // 爬梯顺序：优先上一次成功的变体，其余按默认顺序
        var kinds = EDIDGenerator.VariantKind.allCases
        let key = DisplayManager.identityKey(for: display.id)
        if let last = settings.edidVariants?[key],
           let kind = EDIDGenerator.VariantKind(rawValue: last),
           let idx = kinds.firstIndex(of: kind) {
            kinds.remove(at: idx)
            kinds.insert(kind, at: 0)
        }

        for kind in kinds {
            guard let variant = EDIDGenerator.make(kind, from: base) else { continue }
            // 定点注入：只动这一块屏（多屏正确性）
            try EDIDInjector.inject(variant.data, for: display.id)
            // 原始 EDID 给更长的协商确认窗口，防止把"还没协商完"
            // 误判为"原始 EDID 失败"而滑向档位更少的变体
            guard await sampleCountAfterRenegotiation(generous: kind == .original,
                                                      on: display.id) > 0 else { continue }

            // 记住有效变体，供下次直击
            if settings.edidVariants == nil { settings.edidVariants = [:] }
            settings.edidVariants?[key] = kind.rawValue
            AppSettings.save(settings)
            await restorePreferredModes()
            if kind == .original {
                return L10n.tr("✅ HiDPI 已解锁（注入显示器自身 EDID）。",
                               "✅ HiDPI enabled (display's own EDID injected).")
            }
            return L10n.tr("✅ HiDPI 已解锁（使用\(kind.displayName)）。",
                           "✅ HiDPI enabled (via \(kind.displayName)).")
        }
        throw UnlockError.allVariantsFailed
    }

    /// 注入后等待重新协商并采样目标屏的 HiDPI 档位数（取最大值）。
    /// generous = 原始 EDID 用长窗口（3s/5s/2s 三次采样，共约 10 秒）
    private func sampleCountAfterRenegotiation(generous: Bool = false,
                                               on displayID: CGDirectDisplayID) async -> Int {
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        refresh()
        var best = hidpiCounts[displayID] ?? 0
        let waits: [UInt64] = generous ? [5_000_000_000, 2_000_000_000] : [1_500_000_000]
        for wait in waits {
            guard best == 0 else { break }
            try? await Task.sleep(nanoseconds: wait)
            refresh()
            best = max(best, hidpiCounts[displayID] ?? 0)
        }
        return best
    }

    /// 手动解锁按钮
    func unlockHiDPI(for display: DisplayUnit) {
        runTask(named: L10n.tr("正在解锁 HiDPI…", "Enabling HiDPI…")) {
            try await self.performUnlock(for: display)
        } completion: { result in
            switch result {
            case .success(let detail):
                self.message = detail
            case .failure(let error):
                self.message = "❌ \(error.localizedDescription)"
            }
        }
    }

    /// 还原显示器原始身份（撤销虚拟 EDID，一切回到系统默认）
    func restoreIdentity() {
        runTask(named: L10n.tr("正在还原显示器身份…", "Restoring original display identity…")) {
            try EDIDInjector.resetAll()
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

    // MARK: 自检并修复（程序化检测，不靠人眼）

    /// 逐台外接屏体检：连接/解锁/当前档 HiDPI/原生顶档在表。
    /// 发现问题自动走修复爬梯，复检后输出报告。
    func selfCheckAndRepair() {
        runTask(named: L10n.tr("正在自检…", "Running self-check…")) {
            var lines = try await self.auditPass()
            if lines.contains(where: { $0.hasPrefix("⚠️") || $0.hasPrefix("❌") }) {
                lines.append(L10n.tr("—— 发现问题，自动修复中…", "—— Issues found, repairing…"))
                // 逐台定点修复所有锁定屏
                self.refresh()
                for display in self.externalDisplays
                where (self.hidpiCounts[display.id] ?? 0) == 0 {
                    _ = try await self.performUnlock(for: display)
                }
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
            if count < 10 {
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

    func setShowAllResolutions(_ on: Bool) {
        settings.showAllResolutions = on
        AppSettings.save(settings)
        refresh()
        message = on
            ? L10n.tr("档位菜单已与系统设置对齐：1x 档会标注“模糊”。",
                      "Mode menu now matches System Settings: 1x modes are marked blurry.")
            : L10n.tr("档位菜单恢复为只列 HiDPI 清晰档。",
                      "Mode menu back to HiDPI-only.")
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

/// 解锁失败
private enum UnlockError: LocalizedError {
    case allVariantsFailed

    var errorDescription: String? {
        L10n.tr("尝试了全部 EDID 变体仍无法解锁——这台显示器可能暂不支持自动解锁。",
                "Tried every EDID variant without success — this display may not be supported yet.")
    }
}
