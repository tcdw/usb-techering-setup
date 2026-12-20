import Darwin
import Foundation
import SystemConfiguration

public struct HardwarePort: Sendable, Hashable {
    /// 硬件端口名（如 CGL-W00），等同 `networksetup -listallhardwareports` 的 Hardware Port
    public let name: String
    /// BSD 接口名（如 en11）
    public let device: String
    /// MAC 地址
    public let ether: String

    public init(name: String, device: String, ether: String) {
        self.name = name
        self.device = device
        self.ether = ether
    }
}

/// macOS 主机侧网络接口操作。
/// 读取用 SystemConfiguration / getifaddrs，写入仍走 networksetup（与原脚本一致）。
public enum HostNetwork {
    static let networksetup = "/usr/sbin/networksetup"

    public static func listHardwarePorts() -> [HardwarePort] {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [] }
        return interfaces.compactMap { iface in
            guard let name = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?,
                  let device = SCNetworkInterfaceGetBSDName(iface) as String?
            else { return nil }
            let ether = SCNetworkInterfaceGetHardwareAddressString(iface) as String? ?? ""
            return HardwarePort(name: name, device: device, ether: ether)
        }
    }

    /// 根据 adb 返回的 model 生成可能的硬件端口名称匹配模式。
    /// 实际观察到：adb model = CGL_W00，macOS port = CGL-W00，所以同时考虑下划线和连字符。
    public static func portNamePatterns(model: String) -> [String] {
        var seen = Set<String>()
        return [model, model.replacingOccurrences(of: "_", with: "-"), model.replacingOccurrences(of: "-", with: "_")]
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 找到对应平板 model 的硬件端口（如 CGL-W00）
    public static func findTabletPort(model: String, in ports: [HardwarePort]? = nil) -> HardwarePort? {
        let patterns = portNamePatterns(model: model)
        return (ports ?? listHardwarePorts()).first { port in
            patterns.contains { port.name.contains($0) }
        }
    }

    /// 接口当前的第一个 IPv4 地址
    public static func ipv4Address(of bsdName: String) -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET),
                  String(cString: ifa.ifa_name) == bsdName
            else { continue }
            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            return IPv4.toString(UInt32(bigEndian: sin.sin_addr.s_addr))
        }
        return nil
    }

    /// networksetup 的 -setmanual / -setdhcp 需要的是「网络服务名」。
    /// 通常与硬件端口同名，但用户可能改过，这里按 BSD 名查实际的服务名，查不到再退回端口名。
    public static func networkServiceName(for port: HardwarePort) -> String {
        guard let prefs = SCPreferencesCreate(nil, "USBTethering" as CFString, nil),
              let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService]
        else { return port.name }
        for service in services {
            guard let iface = SCNetworkServiceGetInterface(service),
                  SCNetworkInterfaceGetBSDName(iface) as String? == port.device,
                  let name = SCNetworkServiceGetName(service) as String?
            else { continue }
            return name
        }
        return port.name
    }

    public static func setManualArguments(service: String, ip: String, netmask: String, router: String) -> [String] {
        ["-setmanual", service, ip, netmask, router]
    }

    public static func setDHCPArguments(service: String) -> [String] {
        ["-setdhcp", service]
    }
}
