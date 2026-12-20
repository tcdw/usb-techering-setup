import Foundation

/// IPv4 / CIDR 计算工具（与原脚本的 cidrToNetmask / ipToInt / intToIp / pickHostIp 等价）
public enum IPv4 {
    public struct InvalidAddress: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// 把 CIDR 前缀长度转换为点分十进制掩码
    public static func netmask(prefix: Int) throws -> String {
        try toString(mask(prefix: prefix))
    }

    static func mask(prefix: Int) throws -> UInt32 {
        guard (0...32).contains(prefix) else {
            throw InvalidAddress(message: "非法的 CIDR 前缀长度: \(prefix)")
        }
        return prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix)
    }

    public static func toUInt32(_ ip: String) throws -> UInt32 {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4 else {
            throw InvalidAddress(message: "非法 IP 地址: \(ip)")
        }
        return octets.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func toString(_ n: UInt32) -> String {
        [24, 16, 8, 0].map { String((n >> UInt32($0)) & 0xff) }.joined(separator: ".")
    }

    /// 是否为合法的 IPv4 字面量（每段 0-255）
    public static func isValid(_ ip: String) -> Bool {
        guard ip.wholeMatch(of: /\d{1,3}(\.\d{1,3}){3}/) != nil else { return false }
        return (try? toUInt32(ip)) != nil
    }

    /// 在与 tabletIP/prefix 同段的子网中，挑选一个不与平板冲突的 Host IP。
    /// 策略：取平板 IP 末位 ±1，避开网络地址、广播地址、以及平板自身的 IP。
    public static func pickHostIP(tabletIP: String, prefix: Int) throws -> String {
        let mask = try mask(prefix: prefix)
        let tablet = try toUInt32(tabletIP)
        let network = tablet & mask
        let broadcast = network | ~mask

        for cand in [Int64(tablet) - 1, Int64(tablet) + 1]
        where cand > Int64(network) && cand < Int64(broadcast) && cand != Int64(tablet) {
            return toString(UInt32(cand))
        }
        throw InvalidAddress(message: "无法在子网 \(toString(network))/\(prefix) 中找到可用的本机 IP")
    }
}
