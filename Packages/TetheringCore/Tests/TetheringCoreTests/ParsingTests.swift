import Testing
@testable import TetheringCore

struct ParsingTests {
    @Test func parseDevices() {
        let output = """
        * daemon not running; starting now at tcp:5037
        * daemon started successfully
        List of devices attached
        AWCRBB6309000394       device usb:34603008X product:CGL-W00 model:CGL_W00 device:HNCGL-Q transport_id:3
        192.168.1.5:5555       device product:panther model:Pixel_7 device:panther transport_id:4
        R58M12345              unauthorized usb:1-1 transport_id:5

        """
        let devices = AdbClient.parseDevices(output)
        #expect(devices == [
            AdbDevice(serial: "AWCRBB6309000394", state: "device", isUSB: true, model: "CGL_W00"),
            AdbDevice(serial: "192.168.1.5:5555", state: "device", isUSB: false, model: "Pixel_7"),
            AdbDevice(serial: "R58M12345", state: "unauthorized", isUSB: true, model: nil),
        ])
        #expect(AdbClient.parseDevices("List of devices attached\n\n").isEmpty)
    }

    @Test func parseTabletAddress() {
        #expect(AdbClient.parseTabletAddress("ncm0             UP             192.168.66.153/24 \n")
            == TabletAddress(ip: "192.168.66.153", prefix: 24))
        #expect(AdbClient.parseTabletAddress("") == nil)
        #expect(AdbClient.parseTabletAddress("Device \"ncm0\" does not exist.") == nil)
    }

    @Test func parseWifiStatus() {
        // Android 17 上 Wi-Fi 关闭时的真实输出
        #expect(AdbClient.parseWifiStatus("Wifi is disabled\nWifi scanning is always available\n")
            == WifiStatus(enabled: false, connection: .disconnected))

        let connected = """
        Wifi is enabled
        Wifi scanning is always available
        Wifi verbose logging is disabled
        ==== Primary ClientModeManager instance ====
        Wifi is connected to "Home 5G"
        WifiInfo: SSID: "Home 5G", BSSID: 00:11:22:33:44:55, RSSI: -48
        """
        #expect(AdbClient.parseWifiStatus(connected) == WifiStatus(enabled: true, connection: .connected(ssid: "Home 5G")))
        #expect(AdbClient.parseWifiStatus("Wifi is enabled\nWifi is connected to <unknown ssid>")
            == WifiStatus(enabled: true, connection: .connected(ssid: nil)))
        #expect(AdbClient.parseWifiStatus("Wifi is enabled\nWifi is not connected")
            == WifiStatus(enabled: true, connection: .disconnected))
        #expect(AdbClient.parseWifiStatus("Wifi is enabled\n")
            == WifiStatus(enabled: true, connection: .unknown))
        #expect(AdbClient.parseWifiStatus("Unknown command: status") == nil)
        #expect(AdbClient.parseWifiStatus("") == nil)
    }

    @Test func parseWifiOnSetting() {
        #expect(AdbClient.parseWifiOnSetting("1\n")?.enabled == true)
        #expect(AdbClient.parseWifiOnSetting("2")?.enabled == true)
        #expect(AdbClient.parseWifiOnSetting("0")?.enabled == false)
        #expect(AdbClient.parseWifiOnSetting("3")?.enabled == false)
        #expect(AdbClient.parseWifiOnSetting("null") == nil)
    }

    @Test func wifiSummary() {
        #expect(WifiStatus(enabled: false, connection: .disconnected).summary == "已关闭")
        #expect(WifiStatus(enabled: true, connection: .connected(ssid: "Home")).summary == "已开启，已连接「Home」")
        #expect(WifiStatus(enabled: true, connection: .disconnected).summary == "已开启，未连接")
    }

    @Test func portMatching() {
        #expect(HostNetwork.portNamePatterns(model: "CGL_W00") == ["CGL_W00", "CGL-W00"])
        #expect(HostNetwork.portNamePatterns(model: "SM-X710") == ["SM-X710", "SM_X710"])

        let ports = [
            HardwarePort(name: "Wi-Fi", device: "en0", ether: "f8:4d:89:81:1a:a1"),
            HardwarePort(name: "CGL-W00", device: "en30", ether: "ee:30:05:f7:9c:43"),
        ]
        #expect(HostNetwork.findTabletPort(model: "CGL_W00", in: ports)?.device == "en30")
        #expect(HostNetwork.findTabletPort(model: "Pixel_7", in: ports) == nil)
    }

    @Test func deviceProblems() {
        #expect(DeviceProblem.forState(of: AdbDevice(serial: "a", state: "device", isUSB: true, model: "m")) == nil)
        #expect(DeviceProblem.forState(of: AdbDevice(serial: "a", state: "unauthorized", isUSB: true, model: nil))?
            .title.contains("未授权") == true)
        #expect(DeviceProblem.forState(of: AdbDevice(serial: "a", state: "offline", isUSB: true, model: nil))?
            .title.contains("offline") == true)
    }

    @Test func quoting() {
        #expect(ProcessRunner.shellQuote("CGL-W00") == "'CGL-W00'")
        #expect(ProcessRunner.shellQuote("it's") == #"'it'\''s'"#)
        #expect(ProcessRunner.appleScriptString(#"a "b" \c"#) == #""a \"b\" \\c""#)
    }

    @Test func processRunner() async throws {
        let r = try await ProcessRunner.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        #expect(r.exitCode == 3)
        #expect(r.stdout == "out\n")
        #expect(r.stderr == "err\n")
        #expect(!r.timedOut)

        let slow = try await ProcessRunner.run("/bin/sleep", ["5"], timeout: 0.3)
        #expect(slow.timedOut)
    }
}
