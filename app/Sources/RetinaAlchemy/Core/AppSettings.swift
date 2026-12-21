import Foundation
import CoreGraphics
import ServiceManagement

// MARK: - 用户设置（单文件 JSON，看得见、可手删，零残留）

/// 记住的档位偏好
struct PreferredModeRecord: Codable, Hashable {
    var pointWidth: Int
    var pointHeight: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var refreshRate: Double

    init(from mode: DisplayModeInfo) {
        pointWidth = mode.pointWidth
        pointHeight = mode.pointHeight
        pixelWidth = mode.pixelWidth
        pixelHeight = mode.pixelHeight
        refreshRate = mode.refreshRate
    }

    var asDisplayModeInfo: DisplayModeInfo {
        DisplayModeInfo(pointWidth: pointWidth, pointHeight: pointHeight,
                        pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                        refreshRate: refreshRate)
    }
}

/// 用户添加的"系统本来没有的档位"（如 LG 便携屏的 2000×3200）。
/// 系统自己不会生成它，靠特权助手注入生成；记下来是为了重启/重插后自动恢复。
struct CustomTierRecord: Codable, Hashable {
    /// 渲染缓冲尺寸，按面板原生方向（EDID 的横向）记录
    var bufferWidth: Int
    var bufferHeight: Int
    var refreshRate: Double

    /// 与一个系统档位是否是同一档（横竖屏通用：两边都按"大边×小边"比）
    func matches(_ mode: DisplayModeInfo) -> Bool {
        [bufferWidth, bufferHeight].sorted() == [mode.pixelWidth, mode.pixelHeight].sorted()
            && abs(refreshRate - mode.refreshRate) < 0.5
    }

    /// 菜单里实际出现的写法 = 界面实际大小（缓冲的一半；竖屏时宽高对调）
    func label(portrait: Bool) -> String {
        let w = bufferWidth / 2, h = bufferHeight / 2
        return portrait ? "\(h)×\(w)" : "\(w)×\(h)"
    }
}

struct AppSettings: Codable {
    /// 自动解锁新接入的未解锁外接屏（默认开，产品核心承诺）
    var autoUnlock = true
    /// 界面语言（nil = 跟随系统）
    var language: AppLanguage?
    /// 档位菜单是否显示 1x 档（对齐系统设置的完整列表；HiDPI 与 1x 分区陈列）
    var showAllResolutions = true
    /// 按显示器序列号记住的外接屏亮度（0-100），唤醒/重连时自动恢复
    var displayBrightness: [String: Int] = [:]
    /// 是否记住并自动恢复外接屏亮度
    var rememberBrightness = true
    /// 按显示器身份记住的档位偏好，键为 identityKey
    var displayPreferences: [String: PreferredModeRecord] = [:]
    /// 按显示器身份记住的"哪种 EDID 变体解锁成功"，键为 identityKey
    var edidVariants: [String: String]?
    /// 按显示器身份记住的"系统本来没有的档位"，键为 identityKey（v0.5）
    var customTiers: [String: CustomTierRecord]?

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("RetinaAlchemy/settings.json")
    }

    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: fileURL) else { return AppSettings() }
        return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    static func save(_ settings: AppSettings) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(settings) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - 后台自动解锁代理（LaunchAgent，用户级、无 root、随 App 分发）

enum UnlockAgent {
    static var label: String { "com.chemistrybus.retinaalchemy.agent" }
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// 代理二进制随 App 分发（RetinaAlchemyAgent）
    static var agentBinaryURL: URL? {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/RetinaAlchemyAgent")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func install() throws {
        guard let binary = agentBinaryURL, FileManager.default.fileExists(atPath: binary.path) else {
            throw NSError(domain: "RetinaAlchemy", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.tr("找不到代理程序", "Agent binary not found")])
        }
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(binary.path)</string>
                <string>agent</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>StartInterval</key><integer>60</integer>
        </dict>
        </plist>
        """
        try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        let uid = getuid()
        _ = run("/bin/launchctl", args: ["bootstrap", "gui/\(uid)", plistURL.path])
    }

    static func uninstall() {
        let uid = getuid()
        _ = run("/bin/launchctl", args: ["bootout", "gui/\(uid)/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    private static func run(_ cmd: String, args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd)
        p.arguments = args
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
}
