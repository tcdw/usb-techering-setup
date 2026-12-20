import Foundation

public struct AdbDevice: Sendable, Hashable, Identifiable {
    public let serial: String
    /// device | unauthorized | offline | ...
    public let state: String
    public let isUSB: Bool
    public let model: String?

    public var id: String { serial }
    public var isUsable: Bool { state == "device" }
    public var displayName: String { model ?? "(unknown model)" }

    public init(serial: String, state: String, isUSB: Bool, model: String?) {
        self.serial = serial
        self.state = state
        self.isUSB = isUSB
        self.model = model
    }
}

/// 设备不可用时给用户看的提示
public struct DeviceProblem: Sendable, Equatable {
    public let title: String
    public let details: [String]

    public init(title: String, details: [String] = []) {
        self.title = title
        self.details = details
    }

    public static let noUSBDevice = DeviceProblem(
        title: "没有检测到通过 USB 连接的 Android 设备",
        details: [
            "请检查：",
            "1. 数据线是否插好（注意有些线只能充电，不能传输数据）",
            "2. 平板上是否已开启「开发者选项」→「USB 调试」",
            "3. 尝试拔出后重新插入 USB",
        ]
    )

    public static func adbUnavailable(_ reason: String) -> DeviceProblem {
        DeviceProblem(
            title: reason,
            details: [
                "请确认已安装 Android Platform Tools（例如 brew install --cask android-platform-tools）",
                "也可以通过菜单「USB Tethering → 选择 adb 路径…」手动指定",
            ]
        )
    }

    public static func missingModel(_ device: AdbDevice) -> DeviceProblem {
        DeviceProblem(title: "设备 \(device.serial) 没有返回 model 信息，无法自动匹配硬件端口")
    }

    /// 设备是否处于可用状态；不可用时返回对应的排查提示
    public static func forState(of d: AdbDevice) -> DeviceProblem? {
        switch d.state {
        case "device":
            return nil
        case "unauthorized":
            return DeviceProblem(
                title: "设备 \(d.serial) 已连接但未授权 USB 调试",
                details: [
                    "请在平板屏幕上：",
                    "1. 查看是否弹出「允许 USB 调试？」的对话框",
                    "2. 勾选「始终允许使用这台计算机」，然后点击「允许」",
                    "如果没有弹窗，可以试试在平板上：「开发者选项」→「撤销 USB 调试授权」→ 重新插拔 USB",
                ]
            )
        case "offline":
            return DeviceProblem(
                title: "设备 \(d.serial) 当前为 offline 状态",
                details: ["请尝试重新插拔 USB，或执行 `adb kill-server` 后重试"]
            )
        default:
            return DeviceProblem(title: "设备 \(d.serial) 当前状态为 \"\(d.state)\"，无法使用")
        }
    }
}

public struct TetheringError: LocalizedError, Sendable {
    public let message: String
    public let details: [String]

    public init(_ message: String, details: [String] = []) {
        self.message = message
        self.details = details
    }

    public init(_ problem: DeviceProblem) {
        self.init(problem.title, details: problem.details)
    }

    public var errorDescription: String? { message }
}

// MARK: - adb 可执行文件定位

/// 从 Finder 启动的 App 拿不到 shell 的 PATH，所以需要自己找 adb
public enum AdbLocator {
    public static let userDefaultsKey = "adbPath"

    public static func candidates(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var list: [String] = []
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let sdk = environment[key], !sdk.isEmpty {
                list.append((sdk as NSString).appendingPathComponent("platform-tools/adb"))
            }
        }
        list.append(NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb")
        list.append("/opt/homebrew/bin/adb")
        list.append("/usr/local/bin/adb")
        return list
    }

    public static func locate(customPath: String?) async -> String? {
        let fm = FileManager.default
        if let customPath, !customPath.isEmpty {
            // 用户显式指定了路径：不再自动兜底，避免悄悄用了别的 adb
            return fm.isExecutableFile(atPath: customPath) ? customPath : nil
        }
        if let hit = candidates().first(where: { fm.isExecutableFile(atPath: $0) }) {
            return hit
        }
        // 最后兜底：问一下登录 shell
        if let r = try? await ProcessRunner.run("/bin/zsh", ["-lc", "command -v adb"], timeout: 5),
           r.exitCode == 0 {
            let path = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if path.hasPrefix("/"), fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}

// MARK: - adb 调用

public struct AdbClient: Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    public func listDevices() async throws -> [AdbDevice] {
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(path, ["devices", "-l"], timeout: 15)
        } catch {
            throw TetheringError(DeviceProblem.adbUnavailable("无法执行 adb（\(path)）: \(error.localizedDescription)"))
        }
        guard result.exitCode == 0 else {
            throw TetheringError(DeviceProblem.adbUnavailable("无法执行 adb（\(path)），exit=\(result.exitCode)"))
        }
        return Self.parseDevices(result.stdout)
    }

    /// 解析 `adb devices -l` 输出
    public static func parseDevices(_ output: String) -> [AdbDevice] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            // 跳过表头和 daemon 启动提示
            guard !line.isEmpty, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let serial = parts.first else { return nil }
            let rest = parts.dropFirst(2).joined(separator: " ")
            let model = rest.firstMatch(of: /model:(\S+)/).map { String($0.1) }
            return AdbDevice(
                serial: serial,
                state: parts.count > 1 ? parts[1] : "unknown",
                isUSB: rest.contains("usb:"),
                model: model
            )
        }
    }

    /// `adb -s <serial> shell <command>`。
    /// 某些 Android 命令（例如 `svc usb getFunctions`）会把结果写到 stderr，
    /// stdout 为空时回退到 stderr。
    public func shell(_ serial: String, _ command: String, timeout: TimeInterval = 20) async throws -> String {
        let r = try await ProcessRunner.run(path, ["-s", serial, "shell", command], timeout: timeout)
        if r.timedOut {
            throw TetheringError("adb shell 执行超时（\(Int(timeout)) 秒）: \(command)")
        }
        guard r.exitCode == 0 else {
            throw TetheringError(
                "adb shell 执行失败 (exit=\(r.exitCode)): \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
            )
        }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? r.stderr : r.stdout
    }
}
