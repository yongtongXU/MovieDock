import Darwin
import SwiftUI

final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = Workspace()
    var window: NSWindow!
    var keys: Any?
    var quitting = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let child = NSMenu(title: title)
            item.submenu = child
            menu.addItem(item)
            return child
        }
        func action(
            _ sub: NSMenu, _ title: String, _ selector: Selector, _ key: String = "",
            _ target: AnyObject? = nil
        ) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.target = target
            sub.addItem(item)
        }
        let app = section("MovieDock")
        action(app, "关于 MovieDock", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        action(app, "显示 NAS 配置文件…", #selector(nasSettings), "", self)
        action(app, "NAS 密码…", #selector(passwords), ",", self)
        app.addItem(.separator())
        action(app, "隐藏 MovieDock", #selector(NSApplication.hide(_:)), "h")
        action(app, "退出 MovieDock", #selector(NSApplication.terminate(_:)), "q")
        let file = section("文件")
        action(file, "选择 movie 根目录…", #selector(open), "o", self)
        action(file, "重新扫描", #selector(refresh), "r", self)
        action(file, "在访达中显示", #selector(reveal), "R", self)
        action(file, "查看整理记录", #selector(reports), "l", self)
        action(file, "查看资料与配图备份", #selector(backups), "B", self)
        action(file, "关闭窗口", #selector(NSWindow.performClose(_:)), "w")
        let edit = section("编辑")
        for (label, sel, key) in [
            ("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"),
            ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
        ] { action(edit, label, NSSelectorFromString(sel), key) }
        action(edit, "搜索影片", #selector(find), "f", self)
        let view = section("预览")
        action(view, "播放或暂停", #selector(play), "p", self)
        action(view, "截为封面和海报", #selector(shot), "E", self)
        action(view, "放大预览", #selector(enlarge), "\r", self)
        let win = section("窗口")
        action(win, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m")
        action(win, "缩放", #selector(NSWindow.performZoom(_:)))
        action(win, "进入或退出全屏", #selector(NSWindow.toggleFullScreen(_:)))
        NSApp.windowsMenu = win
        NSApp.mainMenu = menu
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1300, height: 818),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "MovieDock"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 1085, height: 744)
        window.contentView = NSHostingView(rootView: MainView(w: store).padding(.top, 4))
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        if !testing { window.setFrameAutosaveName("MovieDockNative2") }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.available, e.window == self.window,
                !(self.window.firstResponder is NSTextView),
                e.modifierFlags.intersection([.command, .option, .control]).isEmpty
            else { return e }
            if e.keyCode == 53 && self.store.cinema {
                self.store.cinema = false
                return nil
            }
            if self.store.media.active {
                switch e.keyCode {
                case 49:
                    self.play()
                    return nil
                case 123, 124:
                    self.store.media.seek(self.store.media.position + (e.keyCode == 123 ? -10 : 10))
                    return nil
                default: break
                }
            }
            if e.keyCode == 125 || e.keyCode == 126 {
                let rows = self.store.visible
                if let i = rows.firstIndex(where: { $0.id == self.store.focus }) {
                    self.store.focus = rows[max(0, min(rows.count - 1, i + (e.keyCode == 125 ? 1 : -1)))].id
                    return nil
                }
            }
            return e
        }
        if testing { DispatchQueue.main.async { selfTest(self) } } else { store.rescan() }
    }
    var available: Bool { !store.busy && store.review == nil && NSApp.modalWindow == nil }
    @objc func nasSettings() { if available { editNASConfig() } }
    @objc func passwords() { if available { NASPassword.manage() } }
    @objc func open() { if available { store.folder() } }
    @objc func refresh() { if available { store.rescan() } }
    @objc func reveal() { if available { store.reveal() } }
    @objc func reports() { store.openFolder("记录") }
    @objc func backups() { store.openFolder("配图备份") }
    @objc func find() {
        if available {
            store.cinema = false
            NotificationCenter.default.post(name: Notification.Name("MovieDockFind"), object: nil)
        }
    }
    @objc func play() {
        guard available, let r = store.selected else { return }
        if store.media.active { store.media.toggle() } else { store.media.play(r) }
    }
    @objc func shot() { if available { store.shot() } }
    @objc func enlarge() {
        guard available else { return }
        if store.media.active {
            store.cinema.toggle()
        } else if let p = store.selected?.picture {
            showPicture(p)
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store.busy {
            if notice("任务正在进行", "停止后请再次退出。", action: "停止任务", cancel: "继续运行") { store.stop() }
            return .terminateCancel
        }
        if !store.allowDiscard() { return .terminateCancel }
        store.review?.stop()
        store.remember()
        store.media.stop()
        return .terminateNow
    }
    func applicationWillTerminate(_ n: Notification) { try? fm.removeItem(at: runDir) }
}
umask(0o077)
signal(SIGPIPE, SIG_IGN)
setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin", 1)
let application = NSApplication.shared
application.setActivationPolicy(.regular)
do {
    try runDir.folder()
    try home.folder()
    try home.file("记录").folder()
    try check(!studios.isEmpty && resources.file("config.example.json").exists, "应用资源不完整")
    let delegate = Application()
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
} catch {
    if testing { print(error) } else { warn(error.localizedDescription) }
    exit(1)
}
