import SwiftUI

@main
struct OrielApp: App {
    @NSApplicationDelegateAdaptor(OrielAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @ObservedObject private var l10n = Localization.shared
    var body: some Scene {
        MenuBarExtra {
            windowActions
            Divider()
            Button(L("关于 Oriel")) { NSApp.activate(); NSApp.orderFrontStandardAboutPanel(nil) }
            Button(L("设置…")) { model.showSettings() }.keyboardShortcut(",")
            Button(L("退出 Oriel")) { model.quit() }.keyboardShortcut("q")
        } label: { Image(nsImage: Self.menuBarIcon).accessibilityLabel("Oriel").help("Oriel") }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .appSettings) { Button(L("设置…")) { model.showSettings() }.keyboardShortcut(",") }
            CommandMenu(L("小窗")) { windowActions }
        }
    }
    @ViewBuilder private var windowActions: some View {
        Button(L("新建小窗")) { model.create() }.keyboardShortcut("n")
        if !model.windows.isEmpty {
            Divider()
            ForEach(model.windows) { WindowMenu(window: $0) }
        }
    }
    private static let menuBarIcon: NSImage = {
        let img = Bundle.main.url(forResource: "OrielMenuTemplate", withExtension: "pdf", subdirectory: "Brand").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: "Oriel")!
        img.size = NSSize(width: 18, height: 18); img.isTemplate = true; return img
    }()
}

private struct WindowMenu: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject private var sampler = ResourceSampler.shared
    @ObservedObject var window: MiniWindowSession
    var body: some View {
        Menu(window.menuTitle) {
            let visible = window.snapshot?.isVisible == true
            Button(visible ? L("前置小窗") : L("显示小窗")) { window.show() }
            if visible { Button(L("隐藏小窗")) { window.hide() } }
            Button(L("重命名")) { window.show(); window.requestRename() }
                .disabled(window.snapshot?.isLocked == true)
            Divider()
            Toggle(L("锁定穿透"), isOn: Binding(get: { window.snapshot?.isLocked ?? false }, set: window.setLocked))
            Toggle(L("悬停展开"), isOn: Binding(get: { window.snapshot?.automaticFolding ?? false }, set: window.setAutomaticFolding))
            Toggle(L("边缘唤醒"), isOn: Binding(get: { window.snapshot?.automaticHiding ?? false }, set: window.setAutomaticHiding))
            Toggle(L("在所有桌面显示"), isOn: Binding(get: { window.appearsOnAllSpaces }, set: window.setAppearsOnAllSpaces))
            Divider()
            Button(L("套用默认尺寸与透明度")) { window.applyDefaults() }
            Divider()
            Button(L("关闭小窗")) { window.close() }
            if let usage = sampler.windows[window.id], !usage.isEmpty {
                Divider()
                Text(L("内存 %@，CPU %@", usage.memoryText, usage.cpuText)).help(usage.helpText)
            }
        }
    }
}

@MainActor
final class OrielAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        OrielPalette.applyAppearance(AppModel.shared.preferences.appearance)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { AppModel.shared.openMiniWindow() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppModel.shared.openMiniWindow()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var approved: Set<CloseGuard.Activity.ID> = []
        while true {
            let decision = CloseGuard.decision(intent: .quitting, approved: approved, pending: {
                AppModel.shared.windows.flatMap(\.pendingActivities)
            }, saveNotes: { NotesWorkspace.shared.confirmCanClose() })
            switch decision {
            case .allow: return .terminateNow
            case .cancel: return .terminateCancel
            case .confirm(let message, let ids):
                let alert = NSAlert.make(message.title, message.message, buttons: [message.button, L("取消")], level: .statusBar, destructive: true)
                NSApp.activate()
                guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
                approved = ids
            }
        }
    }
}
