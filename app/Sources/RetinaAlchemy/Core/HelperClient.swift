import Foundation
import Security

// MARK: - 特权助手（v0.5）：安装/卸载/状态 + XPC 客户端
//
// 为什么需要它：要生成"系统本来没有的档位"（如 LG 便携屏的 2000×3200），
// 必须注入一份改过首选时序的 EDID——这件事只有管理员（root）身份做才会被
// 系统采纳，普通身份做会被无视。App 本身保持普通身份，把这一步委托给助手。
//
// 安装方式 = 管理员授权脚本（系统密码框由 macOS 自己弹，我们不接触密码）：
// 把助手复制到 /Library/PrivilegedHelperTools/，登记一份 LaunchDaemon，
// 另写一份 root 持有的"允许调用方"白名单（路径 + 签名哈希）。
// 不用 SMAppService：实测它拒绝自签名的 App（连用户级登记都报
// "plist content is invalid"），要开发者账号签名才行；本方式对签名没有要求。
// 助手不常驻：只在被调用时由系统按需唤起；卸载即删光三处文件，无残留。

enum HelperManager {

    static var serviceName: String { RA_HELPER_SERVICE_NAME }

    /// 安装后的三处落点（卸载时逐一清除）
    static var installedPlist: URL { URL(fileURLWithPath: "/Library/LaunchDaemons/\(serviceName).plist") }
    static var installedHelper: URL { URL(fileURLWithPath: "/Library/PrivilegedHelperTools/\(serviceName)") }
    static var configDir: URL { URL(fileURLWithPath: "/Library/Application Support/RetinaAlchemy", isDirectory: true) }
    static var allowedClientsFile: URL { configDir.appendingPathComponent("allowed-clients") }

    /// 助手是否已安装（以 LaunchDaemons 里的登记表为准）
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: installedPlist.path) }

    /// 安装（弹系统密码框）。密码框是阻塞式的，必须离开主线程调用。
    /// 重复安装 = 先撤旧的再装新的：App 每次更新、重新签名后白名单里的
    /// 签名哈希会对不上，重装一次即对齐。
    static func install() async throws {
        try await Task.detached(priority: .userInitiated) { try runPrivileged(installScript()) }.value
    }

    /// 卸载（同样弹系统密码框）
    static func uninstall() async throws {
        try await Task.detached(priority: .userInitiated) { try runPrivileged(uninstallScript()) }.value
    }

    // MARK: 私有

    private static func q(_ path: String) -> String { "'" + path + "'" }

    private static var bundle: URL { Bundle.main.bundleURL }

    /// 包内的助手程序与登记表模板（必须在 .app 包内运行才有）
    private static var bundledHelper: URL {
        bundle.appendingPathComponent("Contents/MacOS/RetinaAlchemyHelper")
    }
    private static var bundledTemplate: URL {
        bundle.appendingPathComponent("Contents/Resources/helper-daemon.plist")
    }

    private static func installScript() throws -> String {
        let app = bundle.appendingPathComponent("Contents/MacOS/RetinaAlchemy")
        let agent = bundle.appendingPathComponent("Contents/MacOS/RetinaAlchemyAgent")
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundledHelper.path), fm.fileExists(atPath: bundledTemplate.path) else {
            throw NSError(domain: "RetinaAlchemy", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.tr(
                "找不到助手程序——请在 RetinaAlchemy.app 里操作", "Helper program not found — run from inside RetinaAlchemy.app")])
        }
        // 白名单：主程序 + 后台代理，各记"路径 + 签名哈希"
        var lines: [String] = []
        for exe in [app, agent] {
            guard let hash = cdHashHex(of: exe) else {
                throw NSError(domain: "RetinaAlchemy", code: 3, userInfo: [NSLocalizedDescriptionKey: L10n.tr(
                    "读不到程序签名（\(exe.lastPathComponent)）", "Can't read code signature (\(exe.lastPathComponent))")])
            }
            lines.append("\(exe.resolvingSymlinksInPath().path) \(hash)")
        }
        let allow = lines.joined(separator: "\n")
        return """
        set -e
        H=\(q(installedHelper.path)); L=\(q(installedPlist.path)); C=\(q(configDir.path))
        /bin/launchctl bootout system/\(serviceName) 2>/dev/null || true
        /usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools "$C"
        /usr/bin/install -o root -g wheel -m 544 \(q(bundledHelper.path)) "$H"
        /usr/bin/sed "s|__HELPER__|$H|" \(q(bundledTemplate.path)) > "$L"
        /usr/sbin/chown root:wheel "$L"; /bin/chmod 644 "$L"
        /usr/bin/printf '%s\n' \(q(allow)) > \(q(allowedClientsFile.path))
        /usr/sbin/chown root:wheel \(q(allowedClientsFile.path)); /bin/chmod 644 \(q(allowedClientsFile.path))
        /bin/launchctl bootstrap system "$L"
        """
    }

    private static func uninstallScript() -> String {
        """
        H=\(q(installedHelper.path)); L=\(q(installedPlist.path)); C=\(q(configDir.path))
        /bin/launchctl bootout system/\(serviceName) 2>/dev/null || true
        /bin/rm -f "$L" "$H" "\(q(allowedClientsFile.path))"
        /bin/rmdir "$C" 2>/dev/null || true
        """
    }

    /// 请 macOS 弹管理员密码框执行脚本；用户取消或密码错误 = 抛错
    private static func runPrivileged(_ script: String) throws {
        // 脚本交给 AppleScript 的 do shell script：反斜杠和双引号需要转义
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"" + escaped + "\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", source]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw NSError(domain: "RetinaAlchemy", code: 4, userInfo: [NSLocalizedDescriptionKey:
                text.isEmpty ? L10n.tr("已取消或被系统拒绝", "Cancelled or refused by the system") : text])
        }
    }

    /// 可执行文件的签名哈希（小写十六进制）；读不到 = nil。
    /// 直接问 codesign 工具，与系统校验用的是同一份签名数据。
    private static func cdHashHex(of url: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-dv", "--verbose=4", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("CDHash=") }) else { return nil }
        let hex = String(line.dropFirst("CDHash=".count)).lowercased()
        return hex.count == 40 ? hex : nil
    }
}

// MARK: - XPC 客户端（App 与后台代理共用）

final class HelperClient {

    static let shared = HelperClient()

    enum CallResult: Int32 {
        case ok = 1
        case failed = 0
        case rejected = -1       // 助手拒绝了请求（调用方校验未过 / EDID 不合法）
        case unreachable = -2    // 助手未注册或唤起失败
    }

    /// 助手在线性探测（已注册且能应答）
    func ping() async -> Bool {
        await call { proxy, done in
            proxy.ping { done($0 != nil) }
        } ?? false
    }

    /// 助手的应答原文（版本 + 自报的用户号）；连不上 = nil
    func version() async -> String? {
        await call { proxy, done in proxy.ping { done($0 ?? "") } }
    }

    /// 定点注入（只动目标显示器）
    func inject(serial: UInt32, edid: Data) async -> CallResult {
        let raw = await call { (proxy: RAHelperProtocol, done: @escaping (Int32) -> Void) in
            proxy.injectEDID(edid, serial: serial) { done($0) }
        }
        return CallResult(rawValue: raw ?? CallResult.unreachable.rawValue) ?? .unreachable
    }

    /// 还原所有外接显示器的原始身份
    func reset() async -> CallResult {
        let raw = await call { (proxy: RAHelperProtocol, done: @escaping (Int32) -> Void) in
            proxy.reset { done($0) }
        }
        return CallResult(rawValue: raw ?? CallResult.unreachable.rawValue) ?? .unreachable
    }

    // MARK: 私有

    /// 每次调用用一条新连接：首次连接会触发系统按需唤起助手（冷启动约 1 秒内）。
    /// 助手刚被唤起时第一条连接可能被打断，故失败后重试。
    private func call<T>(retries: Int = 2,
                         _ body: @escaping (RAHelperProtocol, @escaping (T) -> Void) -> Void) async -> T? {
        for attempt in 0...retries {
            if let value = await callOnce(body) { return value }
            if attempt < retries { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        return nil
    }

    /// 应答到达即续上调用方——全程不占用、不阻塞任何线程
    private func callOnce<T>(_ body: (RAHelperProtocol, @escaping (T) -> Void) -> Void) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let connection = NSXPCConnection(machServiceName: RA_HELPER_SERVICE_NAME,
                                             options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: RAHelperProtocol.self)

            // 四条路都可能结束一次调用：收到应答、消息出错、连接被作废/打断、超时。
            // 助手没装时连接在发消息前就被作废，此时"出错回调"不会被调用——
            // 只靠它会一直干等，所以每条路都要能收尾。
            let lock = NSLock()
            var resumed = false
            func finish(_ value: T?) {
                lock.lock()
                let first = !resumed
                resumed = true
                lock.unlock()
                guard first else { return }
                connection.invalidate()
                continuation.resume(returning: value)
            }
            connection.invalidationHandler = { finish(nil) }
            connection.interruptionHandler = { finish(nil) }
            connection.resume()

            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                finish(nil)
            } as! RAHelperProtocol
            body(proxy) { value in finish(value) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { finish(nil) }
        }
    }
}
