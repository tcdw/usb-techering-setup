import AppKit
import TetheringCore

@MainActor
final class MainViewController: NSViewController, NSMenuItemValidation {
    private let service = TetheringService()

    // MARK: 设备
    private let devicePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var refreshButton = makeButton(nil, symbol: "arrow.clockwise", action: #selector(refreshClicked(_:)))
    private let hintIcon = NSImageView()
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var chooseADBButton = makeButton("选择 adb…", symbol: nil, action: #selector(chooseADBPath(_:)))
    private lazy var hintRow = NSStackView(views: [hintIcon, hintLabel, chooseADBButton])

    // MARK: 网桥状态
    private let statusDot = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let portValue = MainViewController.makeValueLabel()
    private let interfaceValue = MainViewController.makeValueLabel()
    private let macValue = MainViewController.makeValueLabel()
    private let hostIPValue = MainViewController.makeValueLabel()
    private let tabletIPValue = MainViewController.makeValueLabel()
    private lazy var copyIPButton = makeButton(nil, symbol: "doc.on.doc", action: #selector(copyHostIP(_:)))
    private let tipLabel = NSTextField(wrappingLabelWithString: "")

    // MARK: 操作
    private lazy var setupButton = makeButton("开启网桥", symbol: "bolt.horizontal.circle", action: #selector(setupClicked(_:)))
    private lazy var downButton = makeButton("关闭网桥", symbol: "xmark.circle", action: #selector(downClicked(_:)))
    private let spinner = NSProgressIndicator()
    private let busyLabel = NSTextField(labelWithString: "")

    // MARK: 平板 Wi-Fi
    private let wifiIcon = NSImageView()
    private let wifiLabel = NSTextField(labelWithString: "")
    private lazy var wifiOffButton = makeButton("关闭 Wi-Fi", symbol: "wifi.slash", action: #selector(wifiOffClicked(_:)))
    private lazy var wifiOnButton = makeButton("打开 Wi-Fi", symbol: "wifi", action: #selector(wifiOnClicked(_:)))

    // MARK: 输入 IP
    private let ipField = NSTextField()
    private lazy var typeIPButton = makeButton("输入到平板", symbol: "keyboard", action: #selector(typeIPClicked(_:)))

    // MARK: 日志
    private let logView = LogView()
    private lazy var clearLogButton = makeButton("清空", symbol: "trash", action: #selector(clearLog(_:)))

    // MARK: 状态
    private var devices: [AdbDevice] = []
    private var popupDevices: [AdbDevice]?
    private var selectedSerial: String?
    private var adbError: TetheringError?
    private var hasLoaded = false
    private var hostStatus: BridgeStatus?
    /// 平板 ncm0 地址缓存，key = serial|本机 IP，避免每次轮询都跑 adb shell
    private var tabletAddress: (key: String, value: TabletAddress?)?
    /// 平板 Wi-Fi 状态，每次刷新都重新读取（用户可能在平板上手动切换）
    private var wifiStatus: (serial: String, value: WifiStatus?)?
    private var busy = false
    private var refreshing = false
    private var refreshQueued = false
    private var refreshTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    private var selectedDevice: AdbDevice? {
        devices.first { $0.serial == selectedSerial }
    }

    // MARK: - 生命周期

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 800))

        let statusBox = makeBox("网桥状态", buildStatusContent())
        let wifiBox = makeBox("平板 Wi-Fi", buildWifiContent())
        let typeIPBox = makeBox("向平板输入 IP", buildTypeIPContent())
        let logBox = makeBox("日志", buildLogContent())
        let sections = [buildDeviceSection(), statusBox, buildActionsRow(), wifiBox, typeIPBox, logBox]

        let stack = NSStackView(views: sections)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        for section in sections {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
            guard section !== logBox else { continue }
            // 只让日志区域随窗口拉伸：其它区块用一个略高于 NSStackView 默认 hugging(250) 的
            // 「零高度」约束压到内容的最小高度（嵌套的栈视图没有 intrinsic size，content hugging 对它无效）
            let hug = section.heightAnchor.constraint(equalToConstant: 0)
            hug.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue + 10)
            hug.isActive = true
        }

        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        service.onLog = { [weak self] entry in self?.logView.append(entry) }

        if let saved = UserDefaults.standard.string(forKey: AdbLocator.userDefaultsKey) {
            service.customADBPath = saved
        }
        service.log(.detail, "USB Tethering 已启动，正在检测设备…")
        updateUI()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        Task { await refresh(manual: false) }

        refreshTimer?.invalidate()
        // Timer 只在 default run loop mode 触发，菜单展开时不会刷新设备列表
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.backgroundRefresh() }
        }
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.backgroundRefresh() }
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: - 界面搭建

    private func buildDeviceSection() -> NSView {
        let label = NSTextField(labelWithString: "设备")
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        devicePopup.target = self
        devicePopup.action = #selector(deviceChanged(_:))
        devicePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        devicePopup.addItem(withTitle: "正在检测设备…")
        refreshButton.toolTip = "刷新设备与状态（⌘R）"

        let row = NSStackView(views: [label, devicePopup, refreshButton])
        row.orientation = .horizontal
        row.spacing = 8

        hintIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "提示")
        hintIcon.contentTintColor = .systemOrange
        hintIcon.setContentHuggingPriority(.required, for: .horizontal)
        hintLabel.isSelectable = true
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hintRow.orientation = .horizontal
        hintRow.alignment = .top
        hintRow.spacing = 8
        hintRow.isHidden = true

        let column = NSStackView(views: [row, hintRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        hintRow.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    private func buildStatusContent() -> NSView {
        statusDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        statusDot.symbolConfiguration = .init(pointSize: 9, weight: .regular)
        statusDot.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let statusRow = NSStackView(views: [statusDot, statusLabel])
        statusRow.spacing = 6

        copyIPButton.isBordered = false
        copyIPButton.toolTip = "拷贝本机 IP（⇧⌘C）"
        let hostIPRow = NSStackView(views: [hostIPValue, copyIPButton])
        hostIPRow.spacing = 6

        let grid = NSGridView(views: [
            [Self.makeKeyLabel("状态"), statusRow],
            [Self.makeKeyLabel("硬件端口"), portValue],
            [Self.makeKeyLabel("接口名"), interfaceValue],
            [Self.makeKeyLabel("MAC 地址"), macValue],
            [Self.makeKeyLabel("本机 IPv4"), hostIPRow],
            [Self.makeKeyLabel("平板 IPv4"), tabletIPValue],
        ])
        grid.rowSpacing = 7
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        for i in 0..<grid.numberOfRows {
            grid.row(at: i).yPlacement = .center
        }

        tipLabel.textColor = .secondaryLabelColor
        tipLabel.isSelectable = true
        tipLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let column = NSStackView(views: [grid, tipLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        tipLabel.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        // 栈视图默认以 250 的优先级把子视图拉到同宽，会和表格里标签的 hugging 打平，
        // 导致表格被横向拉伸、key 列跑到右边。降低它让表格保持内容宽度、靠左。
        column.setHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return column
    }

    private func buildActionsRow() -> NSView {
        for button in [setupButton, downButton] {
            button.controlSize = .large
        }
        setupButton.bezelColor = .controlAccentColor
        setupButton.toolTip = "切换平板 USB 功能至 NCM，并为本机 USB 网卡配置静态 IP"
        downButton.toolTip = "平板 USB 功能切回 MTP，本机网卡切回 DHCP"

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        busyLabel.textColor = .secondaryLabelColor

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        row.setViews([setupButton, downButton], in: .leading)
        row.setViews([busyLabel, spinner], in: .trailing)
        return row
    }

    private func buildWifiContent() -> NSView {
        wifiIcon.setContentHuggingPriority(.required, for: .horizontal)
        wifiLabel.lineBreakMode = .byTruncatingTail
        wifiLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        wifiOffButton.toolTip = "关闭后，自动发现局域网主机的串流客户端只能经 USB 网桥找到本机"
        wifiOnButton.toolTip = "通过 adb 重新打开平板 Wi-Fi"

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.setViews([wifiIcon, wifiLabel], in: .leading)
        row.setViews([wifiOffButton, wifiOnButton], in: .trailing)
        return row
    }

    private func buildTypeIPContent() -> NSView {
        ipField.placeholderString = "留空则自动使用本机网桥 IP"
        ipField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        typeIPButton.toolTip = "通过 adb shell input text 输入，不会自动按回车"

        let row = NSStackView(views: [ipField, typeIPButton])
        row.spacing = 8

        let note = NSTextField(wrappingLabelWithString:
            "请先在平板上打开 Moonlight → 添加 PC，并让 IP 输入框处于聚焦状态。输入后不会自动按回车，请在平板上手动确认。")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let column = NSStackView(views: [row, note])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        note.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    private func buildLogContent() -> NSView {
        clearLogButton.controlSize = .small
        clearLogButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let footer = NSStackView()
        footer.setViews([clearLogButton], in: .trailing)

        let column = NSStackView(views: [logView, footer])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        logView.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        footer.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        logView.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        logView.setContentHuggingPriority(.defaultLow, for: .vertical)
        return column
    }

    private func makeBox(_ title: String, _ content: NSView) -> NSBox {
        let box = NSBox()
        box.title = title
        box.titlePosition = .atTop
        content.translatesAutoresizingMaskIntoConstraints = false
        let container = box.contentView!
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        return box
    }

    private func makeButton(_ title: String?, symbol: String?, action: Selector) -> NSButton {
        let button = NSButton(title: title ?? "", target: self, action: action)
        button.bezelStyle = .push
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            button.image = image
            button.imagePosition = title == nil ? .imageOnly : .imageLeading
        }
        return button
    }

    private static func makeKeyLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func makeValueLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "—")
        label.isSelectable = true
        label.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    // MARK: - 刷新

    private func backgroundRefresh() {
        guard !busy, view.window?.isVisible == true else { return }
        Task { await refresh(manual: false) }
    }

    /// 重新枚举 adb 设备并读取主机侧网桥状态。
    /// manual = true 时会强制重新读取平板侧 ncm0 地址。
    private func refresh(manual: Bool) async {
        guard !refreshing else {
            if manual { refreshQueued = true }
            return
        }
        refreshing = true

        do {
            devices = try await service.listUSBDevices()
            adbError = nil
        } catch {
            devices = []
            adbError = error as? TetheringError ?? TetheringError(error.localizedDescription)
        }
        hasLoaded = true

        if selectedDevice == nil {
            selectedSerial = devices.first(where: \.isUsable)?.serial ?? devices.first?.serial
        }
        reloadDevicePopup()

        if let device = selectedDevice, device.isUsable, let model = device.model {
            let status = service.hostStatus(model: model)
            hostStatus = status
            if let hostIP = status.hostIP {
                let key = "\(device.serial)|\(hostIP)"
                if manual || tabletAddress?.key != key {
                    tabletAddress = (key, await service.tabletNCMAddress(serial: device.serial))
                }
            }
        } else {
            hostStatus = nil
        }

        if let device = selectedDevice, device.isUsable {
            wifiStatus = (device.serial, await service.wifiStatus(serial: device.serial))
        } else {
            wifiStatus = nil
        }

        updateUI()
        refreshing = false
        #if DEBUG
        writeSnapshotIfRequested()
        #endif

        if refreshQueued {
            refreshQueued = false
            await refresh(manual: true)
        }
    }

    private func reloadDevicePopup() {
        if popupDevices != devices {
            popupDevices = devices
            devicePopup.removeAllItems()
            if devices.isEmpty {
                devicePopup.addItem(withTitle: adbError == nil ? "未检测到 USB 设备" : "adb 不可用")
            }
            for device in devices {
                var title = "\(device.displayName)  [\(device.serial)]"
                if !device.isUsable { title += "  （\(Self.stateText(device.state))）" }
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = device.serial
                item.image = Self.stateImage(device.state)
                devicePopup.menu?.addItem(item)
            }
        }
        if let index = devicePopup.itemArray.firstIndex(where: { $0.representedObject as? String == selectedSerial }) {
            devicePopup.selectItem(at: index)
        }
    }

    // MARK: - 界面状态

    private func updateUI() {
        let device = selectedDevice

        // 设备提示
        var problem: DeviceProblem?
        if let adbError {
            problem = DeviceProblem(title: adbError.message, details: adbError.details)
        } else if hasLoaded, devices.isEmpty {
            problem = .noUSBDevice
        } else if let device {
            problem = DeviceProblem.forState(of: device) ?? (device.model == nil ? .missingModel(device) : nil)
        }
        if let problem {
            let text = NSMutableAttributedString(
                string: problem.title,
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)]
            )
            if !problem.details.isEmpty {
                text.append(NSAttributedString(
                    string: "\n" + problem.details.joined(separator: "\n"),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]
                ))
            }
            hintLabel.attributedStringValue = text
        }
        hintRow.isHidden = problem == nil
        chooseADBButton.isHidden = adbError == nil

        // 网桥状态
        let ready = device?.isUsable == true && device?.model != nil
        let port = ready ? hostStatus?.port : nil
        let hostIP = port == nil ? nil : hostStatus?.hostIP

        portValue.stringValue = port?.name ?? "—"
        interfaceValue.stringValue = port?.device ?? "—"
        macValue.stringValue = port.map { $0.ether.isEmpty ? "—" : $0.ether } ?? "—"
        hostIPValue.stringValue = hostIP ?? (port == nil ? "—" : "(未分配)")

        var tabletText = "—"
        if let device, let hostIP, let cached = tabletAddress, cached.key == "\(device.serial)|\(hostIP)",
           let address = cached.value {
            tabletText = "\(address.ip)/\(address.prefix)"
        }
        tabletIPValue.stringValue = tabletText

        let dotColor: NSColor
        if !ready {
            dotColor = .tertiaryLabelColor
            statusLabel.stringValue = hasLoaded ? "没有可用设备" : "正在检测…"
            tipLabel.stringValue = ""
        } else if port == nil {
            dotColor = .tertiaryLabelColor
            statusLabel.stringValue = "未开启"
            tipLabel.stringValue = "macOS 上没有对应 \(device!.model!) 的 USB 网络接口，平板可能还没切换到 NCM 模式。点击「开启网桥」即可。"
        } else if hostIP == nil {
            dotColor = .systemOrange
            statusLabel.stringValue = "接口存在，但未拿到 IPv4"
            tipLabel.stringValue = "可能需要重新点击「开启网桥」。"
        } else {
            dotColor = .systemGreen
            statusLabel.stringValue = "已连接"
            tipLabel.stringValue = "💡 在平板的 Moonlight 中手动添加主机时，请填入 \(hostIP!)"
        }
        statusDot.contentTintColor = dotColor
        tipLabel.isHidden = tipLabel.stringValue.isEmpty

        // 平板 Wi-Fi
        let usable = device?.isUsable == true
        let wifi = usable && wifiStatus?.serial == device?.serial ? wifiStatus?.value : nil
        let (wifiSymbol, wifiColor): (String, NSColor) = switch wifi?.enabled {
        case true?: ("wifi", .labelColor)
        case false?: ("wifi.slash", .secondaryLabelColor)
        case nil: ("wifi", .tertiaryLabelColor)
        }
        wifiIcon.image = NSImage(systemSymbolName: wifiSymbol, accessibilityDescription: "Wi-Fi")
        wifiIcon.contentTintColor = wifiColor
        wifiLabel.stringValue = wifi?.summary ?? (usable ? "无法读取 Wi-Fi 状态" : "—")
        wifiLabel.textColor = wifi == nil ? .secondaryLabelColor : .labelColor

        // 按钮
        devicePopup.isEnabled = !busy && !devices.isEmpty
        refreshButton.isEnabled = !busy
        setupButton.isEnabled = !busy && ready
        downButton.isEnabled = !busy && adbError == nil
        typeIPButton.isEnabled = !busy && usable
        // 状态未知时两个都允许点，由 setWifi 自己判断要不要跳过
        wifiOffButton.isEnabled = !busy && usable && wifi?.enabled != false
        wifiOnButton.isEnabled = !busy && usable && wifi?.enabled != true
        copyIPButton.isEnabled = hostIP != nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(resetADBPath(_:)):
            return !busy && service.customADBPath != nil
        case #selector(chooseADBPath(_:)):
            return !busy
        case #selector(refreshClicked(_:)):
            return refreshButton.isEnabled
        case #selector(setupClicked(_:)):
            return setupButton.isEnabled
        case #selector(downClicked(_:)):
            return downButton.isEnabled
        case #selector(typeIPClicked(_:)):
            return typeIPButton.isEnabled
        case #selector(wifiOffClicked(_:)):
            return wifiOffButton.isEnabled
        case #selector(wifiOnClicked(_:)):
            return wifiOnButton.isEnabled
        case #selector(copyHostIP(_:)):
            return copyIPButton.isEnabled
        default:
            return true
        }
    }

    // MARK: - 操作

    /// 串行执行一个操作：期间禁用按钮、暂停轮询，结束后刷新状态
    private func runOperation(_ title: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        busyLabel.stringValue = "\(title)…"
        spinner.startAnimation(nil)
        logView.appendSeparator(title)
        updateUI()

        Task {
            do {
                try await operation()
            } catch {
                service.logError(error)
            }
            busy = false
            busyLabel.stringValue = ""
            spinner.stopAnimation(nil)
            await refresh(manual: true)
        }
    }

    @objc func refreshClicked(_ sender: Any?) {
        Task { await refresh(manual: true) }
    }

    @objc private func deviceChanged(_ sender: NSPopUpButton) {
        guard let serial = sender.selectedItem?.representedObject as? String, serial != selectedSerial else { return }
        selectedSerial = serial
        updateUI()
        Task { await refresh(manual: true) }
    }

    @objc func setupClicked(_ sender: Any?) {
        let serial = selectedSerial
        runOperation("开启网桥") { [service] in
            _ = try await service.setup(serial: serial)
        }
    }

    @objc func downClicked(_ sender: Any?) {
        let serial = selectedSerial
        runOperation("关闭网桥") { [service] in
            try await service.down(serial: serial)
        }
    }

    @objc func typeIPClicked(_ sender: Any?) {
        let serial = selectedSerial
        let ip = ipField.stringValue.trimmingCharacters(in: .whitespaces)
        runOperation("向平板输入 IP") { [service] in
            try await service.typeIP(serial: serial, overrideIP: ip.isEmpty ? nil : ip)
        }
    }

    @objc func wifiOffClicked(_ sender: Any?) {
        let serial = selectedSerial
        runOperation("关闭平板 Wi-Fi") { [service] in
            try await service.setWifi(serial: serial, enabled: false)
        }
    }

    @objc func wifiOnClicked(_ sender: Any?) {
        let serial = selectedSerial
        runOperation("打开平板 Wi-Fi") { [service] in
            try await service.setWifi(serial: serial, enabled: true)
        }
    }

    @objc func copyHostIP(_ sender: Any?) {
        guard copyIPButton.isEnabled else { return }
        let ip = hostIPValue.stringValue
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
        service.log(.detail, "已拷贝本机 IP: \(ip)")
    }

    @objc func clearLog(_ sender: Any?) {
        logView.clear()
    }

    @objc func chooseADBPath(_ sender: Any?) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 adb 可执行文件"
        panel.prompt = "选择"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        let current = service.customADBPath ?? AdbLocator.candidates().first { FileManager.default.fileExists(atPath: $0) }
        if let current {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }

        Task {
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
            let path = url.path
            guard FileManager.default.isExecutableFile(atPath: path) else {
                service.log(.error, "❌ \(path) 不是可执行文件")
                return
            }
            UserDefaults.standard.set(path, forKey: AdbLocator.userDefaultsKey)
            service.customADBPath = path
            service.log(.info, "已设置 adb 路径: \(path)")
            popupDevices = nil
            await refresh(manual: true)
        }
    }

    @objc func resetADBPath(_ sender: Any?) {
        UserDefaults.standard.removeObject(forKey: AdbLocator.userDefaultsKey)
        service.customADBPath = nil
        service.log(.info, "已恢复自动检测 adb 路径")
        popupDevices = nil
        Task { await refresh(manual: true) }
    }

    // MARK: - 小工具

    #if DEBUG
    /// 调试用：设置环境变量 USBT_SNAPSHOT=/path/to.png 时，把窗口内容离屏渲染成 PNG（不需要屏幕录制权限）
    private func writeSnapshotIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["USBT_SNAPSHOT"],
              let contentView = view.window?.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let bounds = contentView.bounds
        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        contentView.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    #endif

    private static func stateText(_ state: String) -> String {
        switch state {
        case "unauthorized": "未授权"
        case "offline": "离线"
        default: state
        }
    }

    private static func stateImage(_ state: String) -> NSImage? {
        let (name, color): (String, NSColor) = switch state {
        case "device": ("checkmark.circle.fill", .systemGreen)
        case "unauthorized": ("lock.fill", .systemOrange)
        default: ("exclamationmark.triangle.fill", .systemYellow)
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: stateText(state))?
            .withSymbolConfiguration(.init(paletteColors: [color]))
    }
}
