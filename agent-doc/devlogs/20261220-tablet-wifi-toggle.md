# USB Tethering - 20261220 通过 adb 开关平板 Wi-Fi

## 背景

Moonlight 这类串流客户端会自动发现局域网里的主机。平板同时连着 Wi-Fi 和 USB 网桥时，客户端可能优先走 Wi-Fi，而不是延迟更低的 USB 网桥。之前只能在平板上手动关 Wi-Fi。

这次在 App 里加上通过 USB 调试开关平板 Wi-Fi 的功能：关掉 Wi-Fi 后，客户端只能经 USB 网桥找到本机。CLI（`tools/network/usb-tethering.ts`）没有对应的子命令。

动手前在 CGL_W00（Android 17，SDK 37）上只读地确认了：

- `cmd wifi help` 里有 `set-wifi-enabled enabled|disabled`；
- Wi-Fi 关闭时，`cmd wifi status` 只输出 `Wifi is disabled` 和 `Wifi scanning is always available` 两行；
- `cmd wifi status` 一次约 0.08 秒，可以跟着界面 3 秒一次的轮询一起读。

## 主要变更

### 1. 读取与解析 Wi-Fi 状态

新增 `Packages/TetheringCore/Sources/TetheringCore/Wifi.swift`。`WifiStatus` 记录开关和连接状态，连接状态分为已连接（带 SSID）、未连接和未知（兜底的读取方式拿不到连接信息）。

读取时优先用 `cmd wifi status`，解析不了再看 `settings get global wifi_on`（`Packages/TetheringCore/Sources/TetheringCore/Wifi.swift:35`）：

```swift
public func wifiStatus(_ serial: String, timeout: TimeInterval = 10) async throws -> WifiStatus {
    if let out = try? await shell(serial, "cmd wifi status", timeout: timeout),
       let status = Self.parseWifiStatus(out) {
        return status
    }
    let out = try await shell(serial, "settings get global wifi_on", timeout: timeout)
    // ...
}
```

`parseWifiStatus`（`Wifi.swift:48`）根据 `Wifi is enabled` / `Wifi is disabled` 判断开关，再从 `Wifi is connected to "<SSID>"` 取出 SSID，`<unknown ssid>` 当作没有 SSID。`parseWifiOnSetting`（`Wifi.swift:72`）把 `wifi_on` 的 1、2 当作开启，0、3 当作关闭（2、3 是和飞行模式相关的取值）。

### 2. 开关流程

`TetheringService.setWifi(serial:enabled:)`（`Packages/TetheringCore/Sources/TetheringCore/TetheringService.swift:317`）沿用 setup / type-ip 的结构：先选设备，再读当前状态，已经是目标状态就跳过。切换优先用 `cmd wifi set-wifi-enabled`，失败时改用 `svc wifi`：

```swift
do {
    _ = try await adb.shell(device.serial, "cmd wifi set-wifi-enabled \(enabled ? "enabled" : "disabled")")
} catch {
    // 较老的系统没有 set-wifi-enabled 子命令
    log(.detail, "   cmd wifi 不可用，改用 svc wifi: \(error.localizedDescription)")
    _ = try await adb.shell(device.serial, "svc wifi \(enabled ? "enable" : "disable")")
}
```

命令返回成功不代表真的切换了：部分厂商系统会拦截，或者在平板上弹确认框。所以命令下发后最多等 10 秒，直到读到的状态变成目标值（`TetheringService.swift:341`）；超时就报错，提示查看平板屏幕或手动切换。关闭成功后，日志会提醒用完记得打开 Wi-Fi。

另一个方法 `wifiStatus(serial:)`（`TetheringService.swift:310`）给界面轮询用，读不到时返回 nil，不写日志。

### 3. 界面

`USBTethering/MainViewController.swift`：

- 在操作按钮和「向平板输入 IP」之间加了「平板 Wi-Fi」区块（`MainViewController.swift:241`）：左边是图标和状态文字，右边是「关闭 Wi-Fi」「打开 Wi-Fi」两个按钮。
- 每次刷新都重新读取 Wi-Fi 状态，并按 serial 记录，切换设备时不会显示上一台设备的状态（`MainViewController.swift:381`）。
- 已经关闭时「关闭 Wi-Fi」置灰，反过来也一样；读不到状态时两个按钮都能点，由 `setWifi` 自己判断要不要跳过（`MainViewController.swift:510`）。

`USBTethering/App.swift` 的「操作」菜单加了「关闭平板 Wi-Fi」「打开平板 Wi-Fi」两项。

离屏截图里，窗口约 735pt 高时日志区已经压到下限 150pt，原来 720 的默认高度不够用了。所以默认内容高度改成 800，最小高度改成 740（`USBTethering/App.swift:21`）。

### 4. 测试与文档

`Packages/TetheringCore/Tests/TetheringCoreTests/ParsingTests.swift` 新增 `parseWifiStatus`、`parseWifiOnSetting`、`wifiSummary` 三个测试，其中 Wi-Fi 关闭的样本是平板上的真实输出。README 的「功能对照」和「和 CLI 的差异」补充了这个功能。

## 验证

```bash
xcodebuild test -project USBTethering.xcodeproj -scheme USBTethering \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData
# Test run with 15 tests in 2 suites passed
# ** TEST SUCCEEDED **

scripts/build-app.sh
# ✅ 已生成 build/USB Tethering.app
```

Debug 构建没有编译警告。用 `USBT_SNAPSHOT` 离屏渲染窗口（当时窗口尺寸还没调整），确认新区块布局正常，Wi-Fi 关闭时「关闭 Wi-Fi」按钮置灰。

真机实测：在 CGL_W00 上用一个临时的 Swift Testing 用例直接调用 `TetheringService.setWifi`，依次打开、关闭、再关闭一次；这个用例跑完后已删除。日志节选（SSID 已打码）：

```txt
[  0.1s]    当前 Wi-Fi: 已关闭
[  0.1s] 🔧 打开平板 Wi-Fi...
[  0.2s] ⏳ 等待 Wi-Fi 状态生效...
[  0.8s] ✅ 平板 Wi-Fi 已打开
[  0.9s] poll: 已开启，未连接
[  1.9s] poll: 已开启，已连接「<SSID>」
...
[  2.1s] 🔧 关闭平板 Wi-Fi...
[  2.1s] ⏳ 等待 Wi-Fi 状态生效...
[  2.2s] ✅ 平板 Wi-Fi 已关闭
...
[  2.2s]    当前 Wi-Fi: 已关闭
[  2.2s] ℹ️  Wi-Fi 已经是关闭状态，跳过
```

- 打开后，真实的 `cmd wifi status` 在 `==== Primary ClientModeManager instance ====` 下一行输出 `Wifi is connected to "<SSID>"`，解析结果与预期一致。
- 切换前后，Mac 侧 `en30` 一直是 `10.93.69.136`，ping 平板 `10.93.69.137` 都在 1.5ms 左右，USB 网桥没有受影响。
- 测试结束时平板 Wi-Fi 恢复为关闭，和测试前一致。

## 提交

```txt
446eb43 feat: toggle tablet Wi-Fi over adb
```
