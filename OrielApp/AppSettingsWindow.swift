import AppKit
import SwiftUI

@MainActor
final class AppSettingsWindow: NSWindowController {
    init(model: AppModel) {
        let w = SettingsPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.contentMinSize = NSSize(width: 480, height: 360)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.contentView = NSHostingView(rootView: AppSettingsView(settings: model.preferences, model: model, hostWindow: { [weak w] in w }))
        w.center()
        w.setFrameAutosaveName("OrielSettings")
        updateTitle()
        NotificationCenter.default.addObserver(self, selector: #selector(updateTitle(_:)), name: .orielLanguageDidChange, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    @objc private func updateTitle(_ notification: Notification? = nil) { window?.title = L("Oriel 设置") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// The settings window closes on ⌘W and Esc even though the menu-bar app has no visible File menu.
private final class SettingsPanelWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil); return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}

private struct AppSettingsView: View {
    /// Where an action's result is shown: directly below the row holding the button that triggered it.
    enum StatusRow { case defaults, data }
    struct Status: Equatable { let id = UUID(), row: StatusRow, text: String, failed: Bool, url: URL? }

    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var settings: AppPreferences
    @ObservedObject var model: AppModel
    let hostWindow: () -> NSWindow?
    @State private var targetWindow: UUID?
    @State private var exporting = false
    @State private var resetting = false
    @State private var showCustom = false
    @State private var status: Status?

    private static let indent: CGFloat = 112

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                group(L("通用")) {
                    pickerRow(L("语言"), selection: Binding(get: { l10n.language }, set: { l10n.setLanguage($0) }), AppLanguage.allCases) { Text($0.displayName).tag($0) }
                    note(L("切换后立即生效，无需重启。")).padding(.top, -5)
                    pickerRow(L("外观"), selection: $settings.appearance, AppAppearance.allCases) { Text($0.displayName).tag($0) }
                }
                group(L("新小窗默认值")) {
                    presetPicker
                    Text(settings.currentPreset.map { L($0.summary) } ?? L("当前为自定义值")).font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).padding(.leading, 2)
                    if showCustom {
                        labeled(L("尺寸")) {
                            HStack(spacing: 6) {
                                TextField(L("宽"), value: $settings.width, format: .number.precision(.fractionLength(0))).accessibilityLabel(L("默认宽度")).accessibilityHint(L("宽 120–900，高 90–1200")).multilineTextAlignment(.center).textFieldStyle(.roundedBorder).frame(width: 62)
                                Text("×").foregroundStyle(OrielPalette.mutedText)
                                TextField(L("高"), value: $settings.height, format: .number.precision(.fractionLength(0))).accessibilityLabel(L("默认高度")).accessibilityHint(L("宽 120–900，高 90–1200")).multilineTextAlignment(.center).textFieldStyle(.roundedBorder).frame(width: 62)
                                Text("pt").foregroundStyle(OrielPalette.mutedText); Spacer(minLength: 0)
                            }
                        }
                        note(L("宽 120–900，高 90–1200"), size: 10).padding(.top, -5)
                        labeled(L("背景")) { opacitySlider($settings.backgroundOpacity, L("背景")) }
                        labeled(L("内容")) { opacitySlider($settings.contentOpacity, L("内容")) }
                    }
                    if !model.windows.isEmpty {
                        labeled(L("目标小窗")) {
                            Picker(L("目标小窗"), selection: $targetWindow) {
                                Text(L("选择小窗")).tag(nil as UUID?)
                                ForEach(Array(zip(model.windows, targetTitles)), id: \.0.id) { w, title in Text(title).tag(Optional(w.id)) }
                            }
                            .labelsHidden().frame(maxWidth: 240, alignment: .leading).accessibilityLabel(L("应用默认设置的目标小窗")); Spacer(minLength: 0)
                        }
                    }
                    HStack(spacing: 8) {
                        Button(L("应用到所选小窗")) {
                            hostWindow()?.makeFirstResponder(nil)
                            guard let targetWindow, let w = model.windows.first(where: { $0.id == targetWindow }) else { return }
                            w.applyDefaults(); report(.defaults, L("已应用到%@", w.name))
                        }.disabled(!model.windows.contains { $0.id == targetWindow })
                        Button(L("恢复默认尺寸与透明度")) { resetting = true }
                    }
                    statusView(for: .defaults)
                    Text(L("选择预设用于新建小窗；自定义可单独调整尺寸与透明度。")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                }
                group(L("自选股")) {
                    pickerRow(L("行情配色"), selection: $settings.stockColorScheme, StockColorScheme.allCases) { Text(L($0.rawValue)).tag($0) }
                }
                group(L("本地数据")) {
                    Text(L("便签、书架、自选股和阅读进度保存在本机。")).font(.system(size: 12)).foregroundStyle(OrielPalette.mutedText)
                    HStack(spacing: 8) {
                        Button(L("导出数据…"), action: chooseExport).disabled(exporting)
                        Button(L("打开数据目录")) {
                            do { try FileManager.default.createDirectory(at: model.dataDirectory, withIntermediateDirectories: true) }
                            catch { report(.data, L("无法打开数据目录：%@", error.localizedDescription), failed: true); return }
                            if !NSWorkspace.shared.open(model.dataDirectory) { report(.data, L("无法打开数据目录：%@", model.dataDirectory.path), failed: true) }
                        }
                        if exporting { ProgressView().controlSize(.small); Text(L("正在导出…")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText) }
                    }
                    statusView(for: .data)
                    Text(L("导出为独立副本，含回收站；暂不支持一键恢复。")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .background(Color(nsColor: OrielPalette.background)).foregroundStyle(OrielPalette.text)
        .font(.system(size: 12)).onAppear { if settings.currentPreset == nil { showCustom = true }; selectOnlyWindow() }
        .onChange(of: settings.currentPreset?.id) { _, id in if id == nil { showCustom = true } }
        .onChange(of: model.windows.map(\.id)) { _, ids in
            if let targetWindow, !ids.contains(targetWindow) { self.targetWindow = nil }
            selectOnlyWindow()
        }
        .alert(L("恢复默认尺寸与透明度？"), isPresented: $resetting) {
            Button(L("取消"), role: .cancel) {}
            Button(L("恢复")) { settings.reset(); showCustom = false; report(.defaults, L("已恢复默认尺寸与透明度；现有小窗保持原样")) }
        } message: { Text(L("新小窗将回到竖版 280 × 360，背景与内容不透明度 75%。外观、行情配色、现有小窗和本地数据不受影响。")) }
    }

    /// Picker titles that tell same-named windows apart: current tab title, hidden state and, if still ambiguous, a position.
    private var targetTitles: [String] {
        let base = model.windows.map { w -> String in
            let detail = w.currentTabTitle.map { "\(w.name) — \($0)" } ?? w.name
            return w.snapshot?.isVisible == false ? L("%@ · 已隐藏", detail) : detail
        }
        var seen: [String: Int] = [:]
        return base.map { title in
            guard base.filter({ $0 == title }).count > 1 else { return title }
            seen[title, default: 0] += 1; return "\(title) (\(seen[title]!))"
        }
    }
    private func selectOnlyWindow() { if targetWindow == nil, model.windows.count == 1 { targetWindow = model.windows[0].id } }

    private var presetPicker: some View {
        let custom = showCustom || settings.currentPreset == nil
        return HStack(spacing: 3) {
            ForEach(WindowPreset.all) { preset in
                let sel = !custom && settings.currentPreset?.id == preset.id
                Button { settings.apply(preset); showCustom = false } label: { cell(presetGlyph(preset, selected: sel), L(preset.title), sel) }.buttonStyle(.plain)
                    .accessibilityLabel(L(preset.title)).accessibilityValue(L(preset.summary)).accessibilityAddTraits(sel ? .isSelected : []).help("\(L(preset.title)) · \(L(preset.summary))")
            }
            Button {
                // Custom values have no preset to fall back to, so the editor can only open, never fold into "selected but collapsed".
                withAnimation(.easeOut(duration: 0.12)) { showCustom = settings.currentPreset == nil ? true : !showCustom }
            } label: {
                cell(Image(systemName: "slider.horizontal.3").font(.system(size: 13, weight: .medium)).foregroundStyle(custom ? OrielPalette.tint : OrielPalette.mutedText).frame(width: 30, height: 28), L("自定义"), custom)
            }.buttonStyle(.plain).accessibilityLabel(L("自定义尺寸与透明度")).accessibilityAddTraits(custom ? .isSelected : []).help(L("自定义尺寸与透明度"))
        }.padding(3).background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 7))
    }

    private func presetGlyph(_ preset: WindowPreset, selected: Bool) -> some View {
        let scale = min(26 / preset.width, 26 / preset.height), shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous), stroke: Color = selected ? OrielPalette.tint : OrielPalette.mutedText.opacity(0.65)
        return ZStack {
            shape.fill(selected ? OrielPalette.tint.opacity(0.09) : .clear); shape.strokeBorder(stroke, lineWidth: 1)
            VStack(spacing: 2) { Rectangle().fill(stroke.opacity(0.65)).frame(height: 2.5); Rectangle().fill(stroke.opacity(0.3)).frame(height: 1).padding(.horizontal, 2.5); Spacer(minLength: 0) }.clipShape(shape)
        }.frame(width: preset.width * scale, height: preset.height * scale).frame(width: 30, height: 28).accessibilityHidden(true)
    }

    private func cell<Icon: View>(_ icon: Icon, _ title: String, _ sel: Bool) -> some View {
        VStack(spacing: 4) { icon; Text(title).font(.system(size: 10, weight: sel ? .semibold : .regular)).foregroundStyle(sel ? OrielPalette.tint : OrielPalette.text) }
            .frame(width: 62, height: 48).background(sel ? Color(nsColor: OrielPalette.surface) : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
    }
    private func pickerRow<T: Identifiable & Hashable, ItemView: View>(_ title: String, selection: Binding<T>, _ items: [T], @ViewBuilder item: @escaping (T) -> ItemView) -> some View {
        labeled(title) { Picker(title, selection: selection) { ForEach(items) { item($0) } }.labelsHidden().frame(maxWidth: 200, alignment: .leading).accessibilityLabel(title) }
    }
    private func group<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 13) { Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader); VStack(alignment: .leading, spacing: 11) { content() } }
    }
    private func labeled<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 12) { Text(label).font(.system(size: 12)).foregroundStyle(OrielPalette.text).frame(width: 100, alignment: .leading); content() }
    }
    /// Helper text for a row, aligned with the control column.
    private func note(_ text: String, size: CGFloat = 11) -> some View {
        Text(text).font(.system(size: size)).foregroundStyle(OrielPalette.mutedText).fixedSize(horizontal: false, vertical: true).padding(.leading, Self.indent)
    }
    private func opacitySlider(_ val: Binding<Double>, _ label: String) -> some View {
        let percent = "\(Int((val.wrappedValue * 100).rounded()))%"
        return HStack(spacing: 8) {
            Slider(value: val, in: AppPreferences.opacityRange).controlSize(.small).tint(OrielPalette.tint).frame(maxWidth: 240)
                .accessibilityLabel(L("默认%@透明度", label)).accessibilityValue(percent)
            Text(percent).font(.system(size: 11).monospacedDigit()).foregroundStyle(OrielPalette.mutedText).frame(width: 36, alignment: .trailing).accessibilityHidden(true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func statusView(for row: StatusRow) -> some View {
        if let status, status.row == row {
            if status.failed {
                orielNotice(status.text).textSelection(.enabled).frame(maxWidth: 420, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.circle").foregroundStyle(OrielPalette.mutedText).accessibilityHidden(true)
                    Text(status.text).foregroundStyle(OrielPalette.mutedText)
                    if let url = status.url { Button(L("查看")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link).foregroundStyle(OrielPalette.tint) }
                    Spacer(minLength: 0)
                }.font(.system(size: 11)).transition(.opacity)
            }
        }
    }
    /// Shows a result under its row and announces it to VoiceOver. Successes fade after 3 s (8 s when they offer "Reveal"); failures stay.
    private func report(_ row: StatusRow, _ text: String, failed: Bool = false, url: URL? = nil) {
        let next = Status(row: row, text: text, failed: failed, url: url); status = next
        NSAccessibility.post(element: hostWindow() ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: (failed ? NSAccessibilityPriorityLevel.high : .medium).rawValue])
        guard !failed else { return }
        let delay: Double = url == nil ? 3 : 8
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if status?.id == next.id { withAnimation(.easeOut(duration: 0.2)) { status = nil } }
        }
    }

    private func chooseExport() {
        guard !exporting else { return }
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L("导出到此处"); p.message = L("将创建新的 Oriel 数据副本文件夹")
        let handler: (NSApplication.ModalResponse) -> Void = { res in
            guard res == .OK, let dst = p.url else { return }; exporting = true; status = nil
            Task {
                defer { exporting = false }
                do { let url = try await model.exportData(to: dst); report(.data, L("数据副本已导出"), url: url) }
                catch { report(.data, L("导出失败：%@", error.localizedDescription), failed: true) }
            }
        }
        if let w = hostWindow(), w.isVisible { p.beginSheetModal(for: w, completionHandler: handler) } else { p.begin(completionHandler: handler) }
    }
}
