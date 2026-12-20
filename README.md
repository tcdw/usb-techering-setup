# USB Tethering

[![Build](https://github.com/tcdw/usb-techering-setup/actions/workflows/build.yml/badge.svg)](https://github.com/tcdw/usb-techering-setup/actions/workflows/build.yml)

`tools/network/usb-tethering.ts` 的原生 macOS 版（Swift + AppKit）。在 macOS 与 Android 平板之间通过 USB NCM 建立网桥，用于 Moonlight 等低延迟串流。

## 下载

每次推送到 `main` 或提交 PR，GitHub Actions 都会跑测试并构建 App。在对应运行的 Summary 页面底部的 Artifacts 里下载 `USB-Tethering-<commit>.zip`。

这个包只做了 ad-hoc 签名，没有公证，下载后第一次打开会被 Gatekeeper 拦下。可以到「系统设置 → 隐私与安全性」里点「仍要打开」，或者执行：

```bash
xattr -dr com.apple.quarantine "/Applications/USB Tethering.app"
```

## 构建

需要 Xcode（macOS 14+）。

用 Xcode 开发：`open USBTethering.xcodeproj`，选 `USBTethering` scheme，⌘R 运行、⌘U 跑测试。

命令行：

```bash
scripts/build-app.sh          # 生成 build/USB Tethering.app（Release，arm64 + x86_64）
scripts/build-app.sh --open   # 生成后直接打开
swift test --package-path Packages/TetheringCore   # 只跑核心逻辑的单元测试
```

Command Line Tools 的 SDK 缺失或损坏时，脚本会自动改用 `/Applications/Xcode.app` 的工具链。

签名默认是「Sign to Run Locally」（ad-hoc）。要用自己的开发者证书，在 Xcode 的 Signing & Capabilities 里选 Team 即可。App 需要调用 adb 和 networksetup，所以不能开 App Sandbox。

## 功能对照

| CLI 子命令 | App 里的对应操作 |
|---|---|
| `setup` | 「开启网桥」：平板 USB 功能切到 `ncm`，等待 ncm0 拿到 IP，按平板 IP ±1 为本机网卡配置静态 IP |
| `status` | 「网桥状态」面板，每 3 秒自动刷新（切回 App 时也会立即刷新） |
| `down` | 「关闭网桥」：平板切回 `mtp`，本机网卡切回 DHCP |
| `type-ip [--ip]` | 「向平板输入 IP」：留空时自动使用本机网桥 IP |
| `-d, --device` | 顶部的设备下拉框 |
| （无） | 「平板 Wi-Fi」：通过 adb 打开或关闭平板 Wi-Fi，状态随轮询刷新 |

## 和 CLI 的差异

- **adb 路径**：从 Finder 启动的 App 拿不到 shell 的 `PATH`，会依次查找 `$ANDROID_HOME`、`~/Library/Android/sdk/platform-tools`、`/opt/homebrew/bin`、`/usr/local/bin`，最后问登录 shell。都找不到时可以在菜单「USB Tethering → 选择 adb 路径…」里手动指定。
- **管理员权限**：`networksetup` 失败时，会弹出系统授权对话框，以管理员身份重试一次（CLI 只会提示加 sudo）。
- **读取接口信息**：硬件端口列表和接口 IPv4 改用 SystemConfiguration / `getifaddrs` 读取，不再解析 `networksetup` / `ifconfig` 的输出。写入仍然调用 `networksetup`，并按 BSD 名查实际的网络服务名，以防服务被改过名。
- **`svc usb setFunctions ncm` 返回非零**：USB 重新枚举时这很常见（见交接文档），这里记一条日志后继续等待 ncm0，不会直接报错退出。
- **命令超时**：adb 调用都有超时，平板卡住时界面不会一直转圈。
- **平板 Wi-Fi 开关**（CLI 没有）：Moonlight 这类自动发现局域网主机的客户端，可能优先走 Wi-Fi 而不是 USB 网桥。关掉平板 Wi-Fi 后，它们只能经网桥找到本机。切换用 `cmd wifi set-wifi-enabled`，不支持时退回 `svc wifi`；下发后会等状态真正变化，部分厂商系统会拦截，10 秒内没生效就报错提示手动切换。

## 目录

```
USBTethering.xcodeproj/     App 工程（唯一负责构建 .app）
USBTethering/               AppKit 界面（纯代码，没有 storyboard）、Info.plist、AppIcon.icns
                            Xcode 同步文件夹：在这里增删文件会自动进入 App 目标
Packages/TetheringCore/     本地 Swift 包：IP 计算、adb、主机网络接口、setup/down/type-ip 流程
  Tests/                    Swift Testing 单元测试（也挂在 App scheme 的 ⌘U 上）
scripts/                    打包脚本、图标生成脚本
```
