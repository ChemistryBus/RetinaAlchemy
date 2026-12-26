import SwiftUI
import AppKit

// MARK: - 菜单栏面板（双语界面 · 卡片化视觉）

private let brandGradient = LinearGradient(
    colors: [Color(red: 0.30, green: 0.14, blue: 0.52),
             Color(red: 0.56, green: 0.35, blue: 0.92)],
    startPoint: .topLeading, endPoint: .bottomTrailing)

private let cardBackground = RoundedRectangle(cornerRadius: 10)
    .fill(Color.primary.opacity(0.05))

struct MenuContentView: View {
    @ObservedObject var model: AppModel

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.1"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if model.externalDisplays.isEmpty {
                emptyState
            } else {
                ForEach(model.externalDisplays) { display in
                    ExternalDisplayCard(display: display, model: model)
                }
            }

            if let builtin = model.builtinDisplay {
                builtinRow(builtin)
            }

            if let message = model.message {
                let iconName = message.hasPrefix("✅") ? "checkmark.circle.fill"
                    : (message.hasPrefix("❌") ? "xmark.circle.fill" : "info.circle.fill")
                let iconColor: Color = message.hasPrefix("✅") ? .green
                    : (message.hasPrefix("❌") ? .red : .secondary)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: iconName)
                        .foregroundStyle(iconColor)
                        .font(.caption)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBackground)
            }

            Divider()
            settingsSection
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 306)
        .onAppear { model.refresh() }
    }

    // MARK: 区块

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(brandGradient))
            Text("RetinaAlchemy")
                .font(.system(size: 14, weight: .bold))
            Spacer()
            Text("v\(version)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "display.and.arrow.down")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text(L10n.tr("未检测到外接显示器", "No external display detected"))
                .font(.callout)
            Text(L10n.tr("插上显示器后面板会自动识别",
                         "Connect a display and reopen this panel"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(cardBackground)
    }

    private func builtinRow(_ builtin: DisplayUnit) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "laptopcomputer")
                .foregroundStyle(.secondary)
            Text(builtin.roleDescription).font(.callout)
            Spacer()
            Text(builtin.currentDescription)
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(cardBackground)
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(L10n.tr("设置", "Settings"))
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Toggle(isOn: Binding(
                get: { model.helperInstalled },
                set: { model.setHelper($0) }
            )) {
                Text(L10n.tr("系统助手（添加系统没有的档位）",
                             "System helper (add modes the system lacks)"))
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            .disabled(model.busy)

            Text(L10n.tr("装一个只做一件事的小程序：以管理员身份把你想要的档位告诉系统。不常驻内存，只在需要时被唤起；取消勾选即彻底移除。安装时系统会要一次开机密码。",
                         "Installs one tiny program that does a single job: tells the system about the mode you want, with administrator rights. It sits idle and is woken only when needed; untick to remove it completely. macOS asks for your password once during install."))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: Binding(
                get: { model.agentEnabled },
                set: { model.setAgent($0) }
            )) {
                Text(L10n.tr("后台自动解锁（关掉界面也生效）", "Background auto-enable (works with window closed)"))
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            .disabled(model.busy)

            Toggle(isOn: Binding(
                get: { model.settings.autoUnlock },
                set: { model.setAutoUnlock($0) }
            )) {
                Text(L10n.tr("自动解锁外接屏（推荐）", "Auto-enable displays (recommended)"))
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            .disabled(model.busy)

            Toggle(isOn: Binding(
                get: { model.settings.rememberBrightness },
                set: { model.setRememberBrightness($0) }
            )) {
                Text(L10n.tr("记住外接屏亮度", "Remember external display brightness"))
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            .disabled(model.busy)

            Picker(L10n.tr("界面语言", "Language"), selection: Binding(
                get: { model.settings.language ?? .system },
                set: { model.setLanguage($0) }
            )) {
                ForEach(AppLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(model.busy)
        }
        .padding(10)
        .background(cardBackground)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.busy {
                ProgressView().controlSize(.small)
            }
            Button {
                model.selfCheckAndRepair()
            } label: {
                Label(L10n.tr("自检并修复", "Self-check & repair"), systemImage: "stethoscope")
                    .font(.callout)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.busy)
            Spacer()
            Button(L10n.tr("退出", "Quit")) { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 外接显示器卡片

private struct ExternalDisplayCard: View {
    let display: DisplayUnit
    @ObservedObject var model: AppModel
    /// 这张卡片等待确认的"要添加的档位"
    private var pendingTier: CustomTierRecord? {
        model.pendingTier?.displayID == display.id ? model.pendingTier?.tier : nil
    }

    private var isPortrait: Bool { display.current.pointHeight > display.current.pointWidth }

    /// HiDPI 档位数（0 = 还没解锁）
    private var hidpiCount: Int { model.hidpiCounts[display.id] ?? 0 }

    /// 档位菜单的数据，规则见 DisplayManager.menuModes（与 SwitchResX 清单一致）
    private var hidpiGroups: [[DisplayModeInfo]] {
        groupByResolution(DisplayManager.menuModes(for: display.id))
    }

    /// 原生最高清档（像素面积最大的 HiDPI 档）
    private var nativeMode: DisplayModeInfo? {
        model.topModes[display.id] ?? hidpiGroups.first?.first
    }

    /// 同一界面尺寸的档位归为一组，组内按刷新率从高到低。输入需已排好序。
    private func groupByResolution(_ modes: [DisplayModeInfo]) -> [[DisplayModeInfo]] {
        var groups: [[DisplayModeInfo]] = []
        var current: [DisplayModeInfo] = []
        var currentKey = ""
        for m in modes {
            let key = "\(m.pointWidth).\(m.pointHeight).\(m.isHiDPI)"
            if key != currentKey {
                if !current.isEmpty { groups.append(current) }
                current = [m]
                currentKey = key
            } else {
                current.append(m)
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// 4K 级显示器判定（用于界面文案的诚实定位）
    private var isFourKClass: Bool {
        (nativeMode?.pixelWidth ?? 0) >= 3840
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                    .foregroundStyle(.purple)
                Text(display.roleDescription).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(display.current.refreshLabel)
                    .font(.caption).foregroundStyle(.secondary)
            }

            Text("\(L10n.tr("当前", "Current")): \(display.currentDescription)")
                .font(.caption).foregroundStyle(.secondary)

            if hidpiCount > 0 {
                Label(L10n.tr("HiDPI 已解锁 · 共 \(hidpiCount) 档",
                              "HiDPI enabled · \(hidpiCount) modes available"),
                      systemImage: "checkmark.seal.fill")
                    .font(.callout)
                    .foregroundStyle(.green)

                if isFourKClass {
                    Text(L10n.tr("4K 屏原生含 HiDPI：本应用补齐档位、亮度与自动化",
                                 "4K panels have native HiDPI: this app adds modes, brightness & automation"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if !model.nativeModeAvailable(on: display) {
                    Label(L10n.tr("已离开原生最高清档，回该档需重插一次视频线或重启（macOS 限制）",
                                  "Away from native top mode — re-plug the cable or reboot to restore it (macOS limitation)"),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                groupedModeMenu

                customTierSection

                Button {
                    model.restoreIdentity()
                } label: {
                    Label(L10n.tr("还原显示器原始身份", "Restore original display identity"),
                          systemImage: "arrow.uturn.backward.circle")
                        .font(.callout)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.busy)
            } else {
                Text(L10n.tr("这块屏正被 macOS 当作普通屏，只有 1 倍像素档。",
                             "macOS treats this display as a plain screen — only 1x modes available."))
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    model.unlockHiDPI(for: display)
                } label: {
                    Label(L10n.tr("解锁 HiDPI", "Enable HiDPI"), systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.busy)
            }

            brightnessRow

            preferenceRow
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .alert(addAlertTitle, isPresented: Binding(
            get: { pendingTier != nil },
            set: { if !$0 { model.pendingTier = nil } }
        )) {
            Button(L10n.tr("添加", "Add")) {
                if let tier = pendingTier { model.addCustomTier(tier, for: display) }
                model.pendingTier = nil
            }
            Button(L10n.tr("取消", "Cancel"), role: .cancel) { model.pendingTier = nil }
        } message: {
            Text(addAlertMessage)
        }
    }

    // MARK: 缺失档位（系统本来没有的档位）

    private var addAlertTitle: String {
        L10n.tr("添加档位 \(pendingTier?.label(portrait: isPortrait) ?? "")？",
                "Add mode \(pendingTier?.label(portrait: isPortrait) ?? "")?")
    }

    /// 讲清风险和还原方法，再让用户点确认
    private var addAlertMessage: String {
        L10n.tr("""
            系统本来不提供这个档位，RetinaAlchemy 会请系统助手为你生成它。添加时屏幕会黑一下再亮起（约 10 秒）。

            如果屏幕一直黑着：拔掉视频线重新插上，或重启电脑，即可回到原状，不会损坏任何东西。

            添加后，原来的最高档会暂时从列表里消失——移除这个档位并重新插线即可找回。这个尺寸在这块屏上若没有出现，会自动撤回。
            """,
                """
            The system doesn't offer this mode; RetinaAlchemy asks the system helper to create it. The screen will go black for a moment and come back (about 10 seconds).

            If the screen stays black: unplug and re-plug the video cable, or restart the Mac. Everything returns to how it was — nothing is damaged.

            After adding, the previous top mode temporarily disappears from the list — remove this mode and re-plug the cable to get it back. If the size doesn't appear on this display, it is withdrawn automatically.
            """)
    }

    @ViewBuilder
    private var customTierSection: some View {
        if let tier = model.customTier(for: display) {
            HStack(spacing: 4) {
                Image(systemName: "plus.square.on.square")
                    .font(.caption2)
                    .foregroundStyle(.purple)
                Text(model.customTierActive(tier, for: display)
                     ? L10n.tr("已添加档位 \(tier.label(portrait: isPortrait)) · 重启/重插后自动恢复",
                               "Added mode \(tier.label(portrait: isPortrait)) · restored after restart/re-plug")
                     : L10n.tr("已添加档位 \(tier.label(portrait: isPortrait)) · 等待恢复",
                               "Added mode \(tier.label(portrait: isPortrait)) · waiting to be restored"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L10n.tr("移除", "Remove")) { model.removeCustomTier(for: display) }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .disabled(model.busy)
            }
        } else if hidpiCount > 0, let tiers = model.missingCandidates[display.id], !tiers.isEmpty {
            HStack {
                Menu {
                    ForEach(tiers, id: \.self) { tier in
                        Button(tier.label(portrait: isPortrait)) { model.pendingTier = (display.id, tier) }
                    }
                } label: {
                    Label(L10n.tr("添加系统没有的档位", "Add a mode the system lacks"),
                          systemImage: "plus.viewfinder")
                        .font(.callout)
                }
                .disabled(model.busy)
                .fixedSize()
                Spacer()
            }
        }
    }

    // MARK: 分层档位菜单

    @ViewBuilder
    private func modeButton(_ mode: DisplayModeInfo) -> some View {
        Button {
            model.apply(mode: mode, on: display)
        } label: {
            // HiDPI 档常规展示；1x 档（开启显示所有分辨率时出现）带模糊标注
            // 与 SwitchResX 一致：HiDPI（Retina）档带标记，普通档不带
            if mode.id == display.current.id {
                Label(mode.isHiDPI ? "\(mode.menuLabel)  HiDPI" : mode.menuLabel, systemImage: "checkmark")
            } else if mode.isHiDPI {
                Text("\(mode.menuLabel)  HiDPI")
            } else {
                Text(mode.menuLabel)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var groupedModeMenu: some View {
        Menu {
            ForEach(hidpiGroups.indices, id: \.self) { gi in
                resolutionEntries(hidpiGroups[gi])
            }
        } label: {
            Label(L10n.tr("切换清晰度档位", "Switch scaling mode"),
                  systemImage: "slider.horizontal.3")
                .font(.callout)
        }
        .disabled(model.busy)
    }

    /// 一个分辨率组：仅一个刷新率 → 直接列；多个刷新率 → 收进子菜单
    @ViewBuilder
    private func resolutionEntries(_ group: [DisplayModeInfo]) -> some View {
        let best = group[0]
        if group.count == 1 {
            modeButton(best)
        } else {
            Menu(best.menuLabel) {
                ForEach(group) { mode in
                    Button {
                        model.apply(mode: mode, on: display)
                    } label: {
                        if mode.id == display.current.id {
                            Label(mode.refreshLabel, systemImage: "checkmark")
                        } else {
                            Text(mode.refreshLabel)
                        }
                    }
                }
            }
        }
    }

    /// 外接屏亮度滑条（仅 DDC 可用的显示器显示）
    @ViewBuilder
    private var brightnessRow: some View {
        if let percent = model.brightness[display.id] {
            HStack(spacing: 8) {
                Image(systemName: percent == 0 ? "sun.min" : "sun.max")
                    .foregroundStyle(.yellow)
                    .font(.callout)
                Slider(value: Binding(
                    get: { Double(percent) },
                    set: { model.setBrightness(display, Int($0.rounded())) }
                ), in: 5...100)
                .controlSize(.small)
                Text("\(percent)%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }

    /// 已记住的档位偏好
    @ViewBuilder
    private var preferenceRow: some View {
        if let pref = model.preference(for: display) {
            HStack(spacing: 4) {
                Image(systemName: "bookmark.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text(L10n.tr("已记住：\(pref.asDisplayModeInfo.chineseDescription)，重连后自动恢复",
                             "Remembered: \(pref.asDisplayModeInfo.chineseDescription), auto-restored on reconnect")
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("清除", "Clear")) { model.clearPreference(for: display) }
                    .font(.caption)
                    .buttonStyle(.borderless)
            }
        }
    }
}
