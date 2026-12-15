import AppKit
import SwiftUI

final class StudioApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let session = Session()
    var window: NSWindow!
    var status: NSStatusItem!
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        NSApp.appearance = NSAppearance(named:.darkAqua)
        let screenSize = NSScreen.main?.visibleFrame.size ?? NSSize(width:1280,height:800)
        let rect = NSRect(x:0,y:0,width:min(832,screenSize.width-44),height:min(654,screenSize.height-48))
        window = NSWindow(contentRect:rect,styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title = appTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(srgbRed:0.067,green:0.071,blue:0.078,alpha:1)
        let view = NSHostingView(rootView:Dashboard(session:session).ignoresSafeArea(.container,edges:.top))
        view.sizingOptions = []
        window.contentView = view
        window.minSize = NSSize(width:744,height:570)
        window.setFrame(rect,display:false)
        window.center()
        window.setFrameAutosaveName("91MAudioCheckWorkspace2")
        session.window = window
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        session.updateMenu = { [weak self] in self?.menuUpdate() }
        createMenus()
        show()
        session.start()
    }
    private func createMenus() {
        let main = NSMenu()
        func section(_ name: String) -> NSMenu {
            let parent = NSMenuItem()
            let menu = NSMenu(title:name)
            parent.submenu = menu
            main.addItem(parent)
            return menu
        }
        let general = section(appTitle)
        general.addItem(withTitle:"About " + appTitle,action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        general.addItem(.separator())
        general.addItem(withTitle:"Hide " + appTitle,action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        general.addItem(withTitle:"Quit " + appTitle,action:#selector(quit),keyEquivalent:"q").target = self
        let file = section("File")
        file.addItem(withTitle:"Check export…",action:#selector(selectExport),keyEquivalent:"o").target = self
        file.addItem(withTitle:"Change watch folder…",action:#selector(chooseFolder),keyEquivalent:"").target = self
        file.addItem(withTitle:"Open watch folder",action:#selector(openRoot),keyEquivalent:"").target = self
        file.addItem(.separator())
        file.addItem(withTitle:"Close window",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = section("Edit")
        edit.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        let win = section("Window")
        win.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        win.addItem(withTitle:"Zoom",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }
    func menuUpdate() {
        let last = session.history.first
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title:String, _ action:Selector? = nil, _ enabled:Bool = true) {
            let itm = NSMenuItem(title:title,action:action,keyEquivalent:"")
            itm.target = self
            itm.isEnabled = action != nil && enabled
            menu.addItem(itm)
        }
        let state = session.state
        let isBusy = session.busy
        let busy = session.progress
        let label = busy?.phase ?? state.rawValue
        let symbol = isBusy ? "waveform" : state == .paused ? "pause.circle" : state == .offline || state == .error ? "exclamationmark.triangle" : "waveform.badge.checkmark"
        let img = NSImage(systemSymbolName:symbol,accessibilityDescription:appTitle) ?? NSImage(systemSymbolName:"waveform",accessibilityDescription:appTitle)
        img?.isTemplate = true
        status.button?.image = img
        status.button?.toolTip = appTitle + "  ·  " + label + "\n" + session.folder.path
        item(appTitle + "  ·  " + label)
        item("Show Audio Check",#selector(show))
        item("Check export…",#selector(selectExport),!isBusy)
        if let last {
            menu.addItem(.separator())
            item(String(last.report.displayName.prefix(40)) + "  ·  " + last.report.verdict)
            item("Show last report",#selector(showReport),!isBusy)
            if last.report.copied { item("Open verified copies",#selector(showCopies)) }
        }
        menu.addItem(.separator())
        item("Open watch folder",#selector(openRoot))
        item("Change watch folder…",#selector(chooseFolder),!isBusy)
        item(state == .paused ? "Resume automatic checks" : state == .watching ? "Pause automatic checks" : "Retry connection",#selector(toggle),!isBusy && state != .starting)
        menu.addItem(.separator())
        item("Quit " + appTitle,#selector(quit))
        status.menu = menu
    }
    @objc func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps:true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
    @objc func showReport() { session.selected = session.history.first?.id; show() }
    @objc func showCopies() { session.open(session.history.first?.report.destination) }
    @objc func openRoot() { session.open(session.folder) }
    @objc func chooseFolder() { show(); session.choose(folderOnly:true) }
    @objc func selectExport() { show(); session.choose(folderOnly:false) }
    @objc func toggle() { session.toggle() }
    @objc func quit() { NSApp.terminate(nil) }
    func windowWillClose(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { session.shutdown() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
let app = NSApplication.shared
let delegate = StudioApp()
app.delegate = delegate
app.run()
