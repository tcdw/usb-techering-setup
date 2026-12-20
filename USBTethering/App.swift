import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.buildMainMenu()

        let window = NSWindow(contentViewController: MainViewController())
        window.title = "USB Tethering"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentMinSize = NSSize(width: 520, height: 740)
        window.setContentSize(NSSize(width: 580, height: 800))
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.makeKeyAndOrderFront(nil)
        self.window = window

        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - 菜单

    private static func buildMainMenu() -> NSMenu {
        let appName = "USB Tethering"
        let mainMenu = NSMenu()

        // App 菜单
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 \(appName)",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "选择 adb 路径…",
                        action: #selector(MainViewController.chooseADBPath(_:)), keyEquivalent: ",")
        appMenu.addItem(withTitle: "自动检测 adb 路径",
                        action: #selector(MainViewController.resetADBPath(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let servicesItem = appMenu.addItem(withTitle: "服务", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu()
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "隐藏其他",
                        action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示",
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(submenu: appMenu, title: appName)

        // 编辑菜单（让输入框支持 ⌘C / ⌘V 等）
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
            .keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        mainMenu.addItem(submenu: editMenu, title: "编辑")

        // 操作菜单
        let actionMenu = NSMenu(title: "操作")
        actionMenu.addItem(withTitle: "刷新", action: #selector(MainViewController.refreshClicked(_:)), keyEquivalent: "r")
        actionMenu.addItem(.separator())
        actionMenu.addItem(withTitle: "开启网桥", action: #selector(MainViewController.setupClicked(_:)), keyEquivalent: "")
        actionMenu.addItem(withTitle: "关闭网桥", action: #selector(MainViewController.downClicked(_:)), keyEquivalent: "")
        actionMenu.addItem(.separator())
        actionMenu.addItem(withTitle: "关闭平板 Wi-Fi",
                           action: #selector(MainViewController.wifiOffClicked(_:)), keyEquivalent: "")
        actionMenu.addItem(withTitle: "打开平板 Wi-Fi",
                           action: #selector(MainViewController.wifiOnClicked(_:)), keyEquivalent: "")
        actionMenu.addItem(.separator())
        actionMenu.addItem(withTitle: "向平板输入 IP",
                           action: #selector(MainViewController.typeIPClicked(_:)), keyEquivalent: "")
        actionMenu.addItem(withTitle: "拷贝本机 IP",
                           action: #selector(MainViewController.copyHostIP(_:)), keyEquivalent: "c")
            .keyEquivalentModifierMask = [.command, .shift]
        actionMenu.addItem(.separator())
        actionMenu.addItem(withTitle: "清空日志", action: #selector(MainViewController.clearLog(_:)), keyEquivalent: "k")
        mainMenu.addItem(submenu: actionMenu, title: "操作")

        // 窗口菜单
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "前置全部窗口",
                           action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        mainMenu.addItem(submenu: windowMenu, title: "窗口")
        NSApp.windowsMenu = windowMenu

        return mainMenu
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}
