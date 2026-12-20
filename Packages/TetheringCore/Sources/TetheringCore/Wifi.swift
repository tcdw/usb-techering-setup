import Foundation

/// 平板 Wi-Fi 的开关与连接状态
public struct WifiStatus: Sendable, Equatable {
    public enum Connection: Sendable, Equatable {
        /// ssid 为 nil 表示系统没有给出（例如 `<unknown ssid>`）
        case connected(ssid: String?)
        case disconnected
        /// 走的是兜底读取方式，拿不到连接信息
        case unknown
    }

    public let enabled: Bool
    public let connection: Connection

    public init(enabled: Bool, connection: Connection) {
        self.enabled = enabled
        self.connection = connection
    }

    /// 给日志和界面用的一句话描述
    public var summary: String {
        guard enabled else { return "已关闭" }
        switch connection {
        case .connected(let ssid?): return "已开启，已连接「\(ssid)」"
        case .connected(nil): return "已开启，已连接"
        case .disconnected: return "已开启，未连接"
        case .unknown: return "已开启"
        }
    }
}

extension AdbClient {
    /// 读取 Wi-Fi 状态：优先 `cmd wifi status`（带连接信息），解析不了再看 `settings get global wifi_on`
    public func wifiStatus(_ serial: String, timeout: TimeInterval = 10) async throws -> WifiStatus {
        if let out = try? await shell(serial, "cmd wifi status", timeout: timeout),
           let status = Self.parseWifiStatus(out) {
            return status
        }
        let out = try await shell(serial, "settings get global wifi_on", timeout: timeout)
        guard let status = Self.parseWifiOnSetting(out) else {
            throw TetheringError("无法读取平板的 Wi-Fi 状态: \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return status
    }

    /// 解析 `cmd wifi status` 的输出
    public static func parseWifiStatus(_ output: String) -> WifiStatus? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains("Wifi is disabled") {
            return WifiStatus(enabled: false, connection: .disconnected)
        }
        guard lines.contains("Wifi is enabled") else { return nil }

        let prefix = "Wifi is connected to "
        if let line = lines.first(where: { $0.hasPrefix(prefix) }) {
            var ssid = String(line.dropFirst(prefix.count))
            if ssid.count >= 2, ssid.hasPrefix("\""), ssid.hasSuffix("\"") {
                ssid = String(ssid.dropFirst().dropLast())
            }
            let known = !ssid.isEmpty && ssid != "<unknown ssid>"
            return WifiStatus(enabled: true, connection: .connected(ssid: known ? ssid : nil))
        }
        if lines.contains("Wifi is not connected") {
            return WifiStatus(enabled: true, connection: .disconnected)
        }
        return WifiStatus(enabled: true, connection: .unknown)
    }

    /// 解析 `settings get global wifi_on`：
    /// 0 关闭、1 开启、2 飞行模式下仍开启、3 因飞行模式关闭
    public static func parseWifiOnSetting(_ output: String) -> WifiStatus? {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1", "2": WifiStatus(enabled: true, connection: .unknown)
        case "0", "3": WifiStatus(enabled: false, connection: .disconnected)
        default: nil
        }
    }
}
