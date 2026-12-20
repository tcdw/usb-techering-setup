import Testing
@testable import TetheringCore

struct IPv4Tests {
    @Test(arguments: [
        (0, "0.0.0.0"),
        (8, "255.0.0.0"),
        (24, "255.255.255.0"),
        (30, "255.255.255.252"),
        (32, "255.255.255.255"),
    ])
    func netmask(prefix: Int, expected: String) throws {
        #expect(try IPv4.netmask(prefix: prefix) == expected)
    }

    @Test func invalidPrefix() {
        #expect(throws: IPv4.InvalidAddress.self) { try IPv4.netmask(prefix: 33) }
        #expect(throws: IPv4.InvalidAddress.self) { try IPv4.netmask(prefix: -1) }
    }

    @Test func roundTrip() throws {
        #expect(try IPv4.toUInt32("192.168.66.153") == 0xC0A8_4299)
        #expect(IPv4.toString(0xC0A8_4299) == "192.168.66.153")
        #expect(throws: IPv4.InvalidAddress.self) { try IPv4.toUInt32("192.168.66") }
        #expect(throws: IPv4.InvalidAddress.self) { try IPv4.toUInt32("192.168.66.256") }
    }

    @Test func pickHostIP() throws {
        // 默认取平板 -1
        #expect(try IPv4.pickHostIP(tabletIP: "192.168.66.153", prefix: 24) == "192.168.66.152")
        // 平板紧贴网络地址时取 +1
        #expect(try IPv4.pickHostIP(tabletIP: "192.168.66.1", prefix: 24) == "192.168.66.2")
        // 平板紧贴广播地址时取 -1
        #expect(try IPv4.pickHostIP(tabletIP: "192.168.66.254", prefix: 24) == "192.168.66.253")
        // /30 只有两个可用地址
        #expect(try IPv4.pickHostIP(tabletIP: "10.0.0.1", prefix: 30) == "10.0.0.2")
        #expect(try IPv4.pickHostIP(tabletIP: "10.0.0.2", prefix: 30) == "10.0.0.1")
    }

    @Test func pickHostIPImpossible() {
        #expect(throws: IPv4.InvalidAddress.self) { try IPv4.pickHostIP(tabletIP: "10.0.0.1", prefix: 31) }
        #expect(throws: IPv4.InvalidAddress.self) { try IPv4.pickHostIP(tabletIP: "0.0.0.0", prefix: 32) }
    }

    @Test(arguments: [
        ("10.93.69.136", true),
        ("0.0.0.0", true),
        ("256.1.1.1", false),
        ("1.2.3", false),
        ("1.2.3.4.5", false),
        ("1.2.3.4'; reboot; '", false),
        ("", false),
    ])
    func validity(ip: String, valid: Bool) {
        #expect(IPv4.isValid(ip) == valid)
    }
}
