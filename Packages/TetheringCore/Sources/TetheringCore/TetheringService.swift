import Foundation

public enum LogLevel: Sendable {
    case info, success, warning, error, detail
}

public struct LogEntry: Sendable {
    public let date: Date
    public let level: LogLevel
    public let message: String
}

public struct TabletAddress: Sendable, Equatable {
    public let ip: String
    public let prefix: Int
}

public struct BridgeStatus: Sendable, Equatable {
    public let port: HardwarePort?
    public let hostIP: String?
}

public struct SetupResult: Sendable {
    public let port: HardwarePort
    public let hostIP: String
    public let tablet: TabletAddress
}

/// setup / down / type-ip 三个流程，对应原脚本的同名子命令。
/// 原脚本里 console.log 的内容改为通过 `onLog` 回调交给界面展示。
@MainActor
public final class TetheringService {
    public var onLog: ((LogEntry) -> Void)?

    /// 用户手动指定的 adb 路径；nil 表示自动检测
    public var customADBPath: String? {
        didSet { if oldValue != customADBPath { cachedClient = nil } }
    }

    private var cachedClient: AdbClient?

    public init() {}

    // MARK: - 日志

    public func log(_ level: LogLevel, _ message: String) {
        onLog?(LogEntry(date: Date(), level: level, message: message))
    }

    public func logError(_ error: Error, level: LogLevel = .error) {
        let mark = level == .error ? "❌ " : "⚠️  "
        if let e = error as? TetheringError {
            log(level, mark + e.message)
            for line in e.details { log(.detail, "   " + line) }
        } else {
            log(level, mark + "发生错误: " + error.localizedDescription)
        }
    }

    // MARK: - adb

    public func adb() async throws -> AdbClient {
        if let cachedClient { return cachedClient }
        guard let path = await AdbLocator.locate(customPath: customADBPath) else {
            let reason = customADBPath.map { "指定的 adb 路径不可执行: \($0)" } ?? "找不到 adb 可执行文件"
            throw TetheringError(.adbUnavailable(reason))
        }
        let client = AdbClient(path: path)
        cachedClient = client
        log(.detail, "使用 adb: \(path)")
        return client
    }

    /// 所有通过 USB 连接的 adb 设备（不过滤状态）
    public func listUSBDevices() async throws -> [AdbDevice] {
        let client = try await adb()
        do {
            return try await client.listDevices().filter(\.isUSB)
        } catch {
            cachedClient = nil
            throw error
        }
    }

    /// 选择要操作的设备（对应原脚本的 selectUsbDevice）。
    /// 设备不可用时返回带排查提示的 failure；adb 本身无法执行时直接抛错。
    private func pickDevice(serial: String?) async throws -> Result<AdbDevice, TetheringError> {
        let usb = try await listUSBDevices()
        guard !usb.isEmpty else { return .failure(TetheringError(.noUSBDevice)) }

        let listing = usb.map { "- \($0.serial)  state=\($0.state)  model=\($0.model ?? "?")" }
        let device: AdbDevice
        if let serial {
            guard let matched = usb.first(where: { $0.serial == serial }) else {
                return .failure(TetheringError(
                    "未在 USB 设备中找到 serial = \"\(serial)\" 的设备",
                    details: ["当前 USB 设备："] + listing
                ))
            }
            device = matched
        } else if usb.count == 1 {
            device = usb[0]
        } else {
            return .failure(TetheringError("检测到多个 USB 设备，请先选择要使用的设备", details: listing))
        }

        if let problem = DeviceProblem.forState(of: device) {
            return .failure(TetheringError(problem))
        }
        return .success(device)
    }

    /// 平板 ncm0 的 IPv4 地址
    public func tabletNCMAddress(serial: String) async -> TabletAddress? {
        guard let client = try? await adb(),
              let out = try? await client.shell(serial, "ip -4 -br addr show ncm0 2>/dev/null", timeout: 10)
        else { return nil }
        return AdbClient.parseTabletAddress(out)
    }

    // MARK: - status

    public func hostStatus(model: String) -> BridgeStatus {
        let port = HostNetwork.findTabletPort(model: model)
        return BridgeStatus(port: port, hostIP: port.flatMap { HostNetwork.ipv4Address(of: $0.device) })
    }

    // MARK: - setup

    public func setup(serial: String?) async throws -> SetupResult {
        log(.info, "🔍 检查 adb 设备状态...")
        let adb = try await adb()
        let device = try await pickDevice(serial: serial).get()
        guard let model = device.model else { throw TetheringError(.missingModel(device)) }
        log(.success, "✅ 已找到 USB 设备: \(device.serial) (\(model))")

        log(.info, "📡 检查当前 USB 功能...")
        let current = try await adb.shell(device.serial, "svc usb getFunctions")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        log(.detail, "   当前: \(current.isEmpty ? "(空)" : current)")

        if current.split(separator: ",").contains("ncm") {
            log(.info, "ℹ️  NCM 已经开启，跳过切换")
        } else {
            log(.info, "🔧 切换 USB 功能至 ncm...")
            do {
                _ = try await adb.shell(device.serial, "svc usb setFunctions ncm")
            } catch {
                // USB 重新枚举时 adb 会断开，命令可能返回非零但实际已经生效
                log(.detail, "   命令返回异常（USB 重新枚举时常见），继续等待: \(error.localizedDescription)")
            }
        }

        log(.info, "⏳ 等待平板侧 ncm0 拿到 IP...")
        guard let tablet = await waitUntil(timeout: .seconds(15), {
            await self.tabletNCMAddress(serial: device.serial)
        }) else {
            throw TetheringError(
                "平板侧 ncm0 没有拿到 IP，平板可能未开启 USB 网络共享系统功能",
                details: ["可以到平板「设置」→「网络共享」中手动开启 USB 网络共享后重试"]
            )
        }
        log(.detail, "   平板 ncm0 IP: \(tablet.ip)/\(tablet.prefix)")

        // 根据平板的网段动态计算本机 IP/掩码
        let plannedIP = try IPv4.pickHostIP(tabletIP: tablet.ip, prefix: tablet.prefix)
        let netmask = try IPv4.netmask(prefix: tablet.prefix)
        log(.detail, "   规划本机 IP : \(plannedIP)/\(tablet.prefix) (mask \(netmask))")

        log(.info, "⏳ 等待 macOS 出现对应的硬件端口...")
        guard let port = await waitUntil(timeout: .seconds(15), { HostNetwork.findTabletPort(model: model) }) else {
            throw TetheringError("等待平板 USB 网络接口出现超时（macOS 端没看到匹配 model=\"\(model)\" 的硬件端口）")
        }
        log(.detail, "   macOS 接口: \(port.device) (\(port.name))")

        log(.info, "🔧 配置 \(port.device) 静态 IP = \(plannedIP)/\(netmask)...")
        try await runNetworksetup(
            HostNetwork.setManualArguments(
                service: HostNetwork.networkServiceName(for: port),
                ip: plannedIP, netmask: netmask, router: tablet.ip
            ),
            action: "配置静态 IP"
        )

        // networksetup 偶尔会卡几秒，等接口真正拿到地址
        let hostIP = await waitUntil(timeout: .seconds(5), interval: .milliseconds(300)) {
            HostNetwork.ipv4Address(of: port.device) == plannedIP ? plannedIP : nil
        } ?? plannedIP

        log(.success, "🎉 USB Tethering 配置完成！")
        log(.detail, "   Mac 接口   : \(port.device) (\(port.name))")
        log(.detail, "   Mac IP     : \(hostIP)")
        log(.detail, "   Tablet IP  : \(tablet.ip)")
        log(.info, "💡 在平板的 Moonlight 中手动添加主机时，请填入: \(hostIP)")
        return SetupResult(port: port, hostIP: hostIP, tablet: tablet)
    }

    // MARK: - down

    public func down(serial: String?) async throws {
        log(.info, "🔍 检查 adb 设备状态...")
        let adb = try await adb()

        // down 时设备可能已经拔掉，允许没有设备，只做主机侧的清理
        var device: AdbDevice?
        switch try await pickDevice(serial: serial) {
        case .success(let d): device = d
        case .failure(let e): logError(e, level: .warning)
        }

        // 先尝试还原 USB 功能至 mtp（平板侧）
        if let device {
            log(.success, "✅ 已找到 USB 设备: \(device.serial)")
            let current = await usbFunctionsRobust(adb, serial: device.serial)
            log(.detail, "   当前 USB 功能: \(current.isEmpty ? "(未知)" : current)")

            if current.split(separator: ",") == ["mtp"] {
                log(.info, "ℹ️  当前已是 mtp，跳过 USB 功能切换")
            } else {
                log(.info, "🔧 切换 USB 功能回 mtp（USB 会重新枚举，adb 会短暂断开）...")
                // 切换时 USB 会被重置；命令本身可能因为连接中断返回非零
                _ = try? await adb.shell(device.serial, "svc usb setFunctions mtp")

                log(.info, "⏳ 等待 adb 重新连接...")
                if await waitForAdbDevice(adb, serial: device.serial) {
                    let after = await usbFunctionsRobust(adb, serial: device.serial)
                    if after == "mtp" {
                        log(.success, "✅ 平板侧 USB 功能已恢复为 mtp")
                    } else if after.isEmpty {
                        log(.warning, "⚠️  无法读取切换后的 USB 功能（adb 仍在抖动），但命令已经下发，通常可以正常使用")
                    } else {
                        log(.warning, "⚠️  切换后 USB 功能为 \"\(after)\"，预期是 mtp")
                    }
                } else {
                    log(.warning, "⚠️  adb 未在超时时间内重新连接，请稍后手动确认平板状态")
                }
            }
        } else {
            log(.info, "ℹ️  跳过平板侧操作（未检测到可用 USB 设备）")
        }

        // 主机侧：把硬件端口设回 DHCP，避免下次 IP 静态化导致冲突
        // 切换 USB 功能后 macOS 端硬件端口可能立刻消失，宽容地等一下
        var port: HardwarePort?
        if let model = device?.model {
            port = await waitUntil(timeout: .milliseconds(2500)) { HostNetwork.findTabletPort(model: model) }
        }
        if let port {
            log(.info, "🔧 将 macOS 接口 \(port.device) (\(port.name)) 切回 DHCP...")
            do {
                try await runNetworksetup(
                    HostNetwork.setDHCPArguments(service: HostNetwork.networkServiceName(for: port)),
                    action: "切回 DHCP"
                )
            } catch {
                logError(error, level: .warning)
            }
        } else if device != nil {
            log(.info, "ℹ️  macOS 上已经看不到对应的硬件端口，无需重置")
        } else {
            log(.info, "ℹ️  没有可用设备，跳过主机侧重置；若接口上仍有静态 IP，可手动执行 networksetup -setdhcp <服务名>")
        }

        log(.success, "✅ USB Tethering 已取消")
    }

    // MARK: - type-ip

    /// 在平板当前聚焦的输入框中通过 `adb shell input text` 输入 IPv4 地址（不自动按回车）
    public func typeIP(serial: String?, overrideIP: String?) async throws {
        log(.info, "🔍 检查 adb 设备状态...")
        let adb = try await adb()
        let device = try await pickDevice(serial: serial).get()
        log(.success, "✅ 已找到 USB 设备: \(device.serial) (\(device.model ?? "?"))")

        let ip: String
        if let overrideIP = overrideIP?.trimmingCharacters(in: .whitespaces), !overrideIP.isEmpty {
            ip = overrideIP
        } else {
            guard let model = device.model else {
                throw TetheringError(
                    "设备 \(device.serial) 没有返回 model 信息，无法自动定位本机 IP",
                    details: ["请在输入框中显式填写要输入的 IP"]
                )
            }
            guard let port = HostNetwork.findTabletPort(model: model) else {
                throw TetheringError(
                    "macOS 上找不到对应 \(model) 的 USB 网络接口，无法自动确定本机 IP",
                    details: ["请先开启网桥，或在输入框中显式填写要输入的 IP"]
                )
            }
            guard let hostIP = HostNetwork.ipv4Address(of: port.device) else {
                throw TetheringError("接口 \(port.device) 还没有 IPv4 地址，请先开启网桥")
            }
            ip = hostIP
        }

        // 只接受 IPv4 字面量：避免把任意字符串拼进 shell 命令
        guard IPv4.isValid(ip) else { throw TetheringError("只能输入 IPv4 地址，收到: \(ip)") }

        log(.info, "⌨️  即将向平板当前聚焦的输入框输入: \(ip)")
        log(.detail, "   请确保平板已经点开 Moonlight → 添加 PC → Manual IP 输入框并聚焦")
        _ = try await adb.shell(device.serial, "input text '\(ip)'")
        log(.success, "✅ 已输入完成（未自动按回车，请在平板上手动确认）")
    }

    // MARK: - Wi-Fi

    /// 平板当前的 Wi-Fi 状态，读不到时返回 nil（用于界面轮询，不写日志）
    public func wifiStatus(serial: String) async -> WifiStatus? {
        guard let client = try? await adb() else { return nil }
        return try? await client.wifiStatus(serial, timeout: 5)
    }

    /// 打开或关闭平板 Wi-Fi。
    /// 关掉后，自动发现局域网主机的串流客户端只能经 USB 网桥找到本机。
    public func setWifi(serial: String?, enabled: Bool) async throws {
        let verb = enabled ? "打开" : "关闭"
        log(.info, "🔍 检查 adb 设备状态...")
        let adb = try await adb()
        let device = try await pickDevice(serial: serial).get()
        log(.success, "✅ 已找到 USB 设备: \(device.serial) (\(device.model ?? "?"))")

        let before = try await adb.wifiStatus(device.serial)
        log(.detail, "   当前 Wi-Fi: \(before.summary)")
        if before.enabled == enabled {
            log(.info, "ℹ️  Wi-Fi 已经是\(enabled ? "开启" : "关闭")状态，跳过")
            return
        }

        log(.info, "🔧 \(verb)平板 Wi-Fi...")
        do {
            _ = try await adb.shell(device.serial, "cmd wifi set-wifi-enabled \(enabled ? "enabled" : "disabled")")
        } catch {
            // 较老的系统没有 set-wifi-enabled 子命令
            log(.detail, "   cmd wifi 不可用，改用 svc wifi: \(error.localizedDescription)")
            _ = try await adb.shell(device.serial, "svc wifi \(enabled ? "enable" : "disable")")
        }

        log(.info, "⏳ 等待 Wi-Fi 状态生效...")
        guard await waitUntil(timeout: .seconds(10), {
            (try? await adb.wifiStatus(device.serial, timeout: 5))?.enabled == enabled ? true : nil
        }) != nil else {
            throw TetheringError(
                "命令已下发，但 Wi-Fi 在 10 秒内没有\(verb)",
                details: [
                    "请看一下平板屏幕上有没有弹出确认框",
                    "部分厂商系统会拦截通过 adb 切换 Wi-Fi，这种情况下请在平板上手动\(verb)",
                ]
            )
        }
        log(.success, "✅ 平板 Wi-Fi 已\(verb)")
        if !enabled {
            log(.info, "💡 串流客户端现在只能经 USB 网桥发现本机；用完记得打开 Wi-Fi")
        }
    }

    // MARK: - 内部工具

    /// 立即执行一次 body，之后每 interval 重试，直到返回非 nil 或超时
    private func waitUntil<T>(
        timeout: Duration,
        interval: Duration = .milliseconds(500),
        _ body: () async -> T?
    ) async -> T? {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let value = await body() { return value }
            try? await Task.sleep(for: interval)
        }
        return nil
    }

    /// 切换 USB 功能时 USB 会重新枚举，等待 adb 设备重新进入 device 状态
    private func waitForAdbDevice(_ adb: AdbClient, serial: String) async -> Bool {
        await waitUntil(timeout: .seconds(15)) {
            let devices = (try? await adb.listDevices()) ?? []
            return devices.contains { $0.serial == serial && $0.isUsable } ? true : nil
        } ?? false
    }

    /// 带重试地读取一次平板的 USB 功能（处理 USB 重置导致的瞬时失败）
    private func usbFunctionsRobust(_ adb: AdbClient, serial: String) async -> String {
        await waitUntil(timeout: .seconds(12)) {
            let out = (try? await adb.shell(serial, "svc usb getFunctions", timeout: 5))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return out?.isEmpty == false ? out : nil
        } ?? ""
    }

    /// 执行 networksetup；普通权限失败时通过系统授权对话框以管理员身份重试
    private func runNetworksetup(_ arguments: [String], action: String) async throws {
        let r = try await ProcessRunner.run(HostNetwork.networksetup, arguments, timeout: 30)
        let output = Self.combinedOutput(r)
        if r.exitCode == 0, !output.contains("** Error") { return }

        log(.warning, "⚠️  networksetup \(action)失败: \(output.isEmpty ? "exit=\(r.exitCode)" : output)")
        if output.contains("not a recognized network service") {
            throw TetheringError("networksetup \(action)失败：找不到对应的网络服务")
        }

        log(.info, "🔐 尝试以管理员权限重新执行，请在系统弹窗中授权...")
        let admin = try await ProcessRunner.runAsAdministrator(
            HostNetwork.networksetup, arguments,
            prompt: "USB Tethering 需要修改 USB 网络接口的 IP 配置。"
        )
        let adminOutput = Self.combinedOutput(admin)
        if admin.exitCode == 0, !adminOutput.contains("** Error") {
            log(.detail, "   已以管理员权限完成")
            return
        }
        if adminOutput.contains("-128") {
            throw TetheringError("已取消管理员授权，networksetup \(action)未完成")
        }
        throw TetheringError("networksetup \(action)失败: \(adminOutput.isEmpty ? "exit=\(admin.exitCode)" : adminOutput)")
    }

    private static func combinedOutput(_ r: ProcessResult) -> String {
        [r.stdout, r.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

extension AdbClient {
    /// 解析 `ip -4 -br addr show ncm0` 输出中的 IP/前缀
    public static func parseTabletAddress(_ output: String) -> TabletAddress? {
        guard let m = output.firstMatch(of: /(\d+\.\d+\.\d+\.\d+)\/(\d+)/),
              let prefix = Int(m.2)
        else { return nil }
        return TabletAddress(ip: String(m.1), prefix: prefix)
    }
}
