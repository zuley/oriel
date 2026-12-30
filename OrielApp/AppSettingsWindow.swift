import AppKit
import SwiftUI

@MainActor
final class AppSettingsWindow: NSWindowController {
    init(model: AppModel) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.contentMinSize = NSSize(width: 480, height: 360)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.contentView = NSHostingView(rootView: AppSettingsView(settings: model.preferences, model: model))
        w.center()
        w.setFrameAutosaveName("OrielSettings")
        updateTitle()
        NotificationCenter.default.addObserver(self, selector: #selector(updateTitle(_:)), name: .orielLanguageDidChange, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    @objc private func updateTitle(_ notification: Notification? = nil) { window?.title = "Oriel · " + L("设置") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct AppSettingsView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var settings: AppPreferences
    @ObservedObject var model: AppModel
    @State private var targetWindow: UUID?
    @State private var exporting = false
    @State private var resetting = false
    @State private var showCustom = false
    @State private var status: (text: String, failed: Bool, url: URL?)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                group(L("通用")) {
                    pickerRow(L("语言"), selection: Binding(get: { l10n.language }, set: { l10n.setLanguage($0) }), AppLanguage.allCases) { Text($0.displayName).tag($0) }
                    Text(L("切换后立即生效，无需重启。")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                    pickerRow(L("外观"), selection: $settings.appearance, AppAppearance.allCases) { Text($0.displayName).tag($0) }
                    pickerRow(L("行情配色"), selection: $settings.stockColorScheme, StockColorScheme.allCases) { Text(L($0.rawValue)).tag($0) }
                }
                group(L("新小窗默认值")) {
                    presetPicker
                    Text(settings.currentPreset.map { L($0.summary) } ?? L("当前为自定义值")).font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).padding(.leading, 2)
                    if showCustom {
                        labeled(L("尺寸")) {
                            HStack(spacing: 6) {
                                TextField(L("宽"), value: $settings.width, format: .number.precision(.fractionLength(0))).accessibilityLabel(L("默认宽度")).multilineTextAlignment(.center).textFieldStyle(.roundedBorder).frame(width: 62)
                                Text("×").foregroundStyle(OrielPalette.mutedText)
                                TextField(L("高"), value: $settings.height, format: .number.precision(.fractionLength(0))).accessibilityLabel(L("默认高度")).multilineTextAlignment(.center).textFieldStyle(.roundedBorder).frame(width: 62)
                                Text("pt").foregroundStyle(OrielPalette.mutedText); Spacer(minLength: 0)
                            }
                        }
                        labeled(L("背景")) { opacitySlider($settings.backgroundOpacity, L("背景")) }
                        labeled(L("内容")) { opacitySlider($settings.contentOpacity, L("内容")) }
                    }
                    if !model.windows.isEmpty {
                        labeled(L("目标小窗")) {
                            Picker(L("目标小窗"), selection: $targetWindow) { Text(L("选择小窗")).tag(nil as UUID?); ForEach(model.windows) { Text($0.name).tag(Optional($0.id)) } }
                                .labelsHidden().frame(maxWidth: 240, alignment: .leading).accessibilityLabel(L("应用默认设置的目标小窗")); Spacer(minLength: 0)
                        }
                    }
                    HStack(spacing: 8) {
                        Button(L("应用到所选小窗")) {
                            NSApp.mainWindow?.makeFirstResponder(nil)
                            guard let targetWindow, let w = model.windows.first(where: { $0.id == targetWindow }) else { return }
                            model.applyDefaults(to: targetWindow); status = (L("已应用到%@", w.name), false, nil)
                        }.disabled(!model.windows.contains { $0.id == targetWindow })
                        Button(L("恢复默认")) { resetting = true }
                    }
                    Text(L("选择预设用于新建小窗；自定义可单独调整尺寸与透明度。")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                }
                group(L("本地数据")) {
                    Text(L("便签、书架、自选股和阅读进度保存在本机。")).foregroundStyle(OrielPalette.mutedText)
                    HStack(spacing: 8) {
                        Button(L("导出数据…"), action: chooseExport).disabled(exporting)
                        Button(L("打开数据目录")) {
                            do { try FileManager.default.createDirectory(at: model.dataDirectory, withIntermediateDirectories: true); NSWorkspace.shared.open(model.dataDirectory) }
                            catch { status = (error.localizedDescription, true, nil) }
                        }
                        if exporting { ProgressView().controlSize(.small); Text(L("正在导出…")).foregroundStyle(OrielPalette.mutedText) }
                    }
                    Text(L("导出为独立副本，含废纸篓；暂不支持一键恢复。")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                }
                if let status {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: status.failed ? "exclamationmark.circle" : "checkmark.circle").foregroundStyle(status.failed ? Color(nsColor: OrielPalette.amber) : OrielPalette.mutedText)
                        Text(status.text).textSelection(.enabled); if let url = status.url { Button(L("查看")) { NSWorkspace.shared.activateFileViewerSelecting([url]) } }; Spacer(minLength: 0)
                    }.font(.system(size: 11))
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .background(Color(nsColor: OrielPalette.background)).foregroundStyle(OrielPalette.text)
        .font(.system(size: 12)).onAppear { if settings.currentPreset == nil { showCustom = true } }
        .onChange(of: settings.currentPreset?.id) { _, id in if id == nil { showCustom = true } }
        .onChange(of: model.windows.map(\.id)) { _, ids in if let targetWindow, !ids.contains(targetWindow) { self.targetWindow = nil } }
        .alert(L("恢复默认设置？"), isPresented: $resetting) {
            Button(L("取消"), role: .cancel) {}; Button(L("恢复")) { settings.reset(); showCustom = false; status = (L("已恢复默认；现有小窗保持原样"), false, nil) }
        } message: { Text(L("不影响便签、书架、自选股和现有小窗。")) }
    }

    private var presetPicker: some View {
        let custom = showCustom || settings.currentPreset == nil
        return HStack(spacing: 3) {
            ForEach(WindowPreset.all) { preset in
                let sel = !custom && settings.currentPreset?.id == preset.id
                Button { settings.apply(preset); showCustom = false } label: { cell(presetGlyph(preset, selected: sel), L(preset.title), sel) }.buttonStyle(.plain)
                    .accessibilityLabel(L(preset.title)).accessibilityValue(L(preset.summary)).accessibilityAddTraits(sel ? .isSelected : []).help("\(L(preset.title)) · \(L(preset.summary))")
            }
            Button { withAnimation(.easeOut(duration: 0.12)) { showCustom.toggle() } } label: {
                cell(Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .medium)).foregroundStyle(custom ? OrielPalette.tint : OrielPalette.mutedText).frame(width: 30, height: 28), L("自定义"), custom)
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
        VStack(alignment: .leading, spacing: 13) { Text(title).font(.system(size: 13, weight: .semibold)); VStack(alignment: .leading, spacing: 11) { content() } }
    }
    private func labeled<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 12) { Text(label).font(.system(size: 12)).foregroundStyle(OrielPalette.mutedText).frame(width: 100, alignment: .leading); content() }
    }
    private func opacitySlider(_ val: Binding<Double>, _ label: String) -> some View {
        Slider(value: val, in: 0...1).controlSize(.small).tint(OrielPalette.tint).frame(maxWidth: 240).accessibilityLabel(L("默认%@透明度", label))
    }

    private func chooseExport() {
        guard let w = NSApp.mainWindow, !exporting else { return }
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L("导出到此处"); p.message = L("将创建新的 Oriel 数据副本文件夹")
        p.beginSheetModal(for: w) { res in
            guard res == .OK, let dst = p.url else { return }; exporting = true; status = nil
            Task { defer { exporting = false }; do { status = (L("数据副本已导出"), false, try await model.exportData(to: dst)) } catch { status = (error.localizedDescription, true, nil) } }
        }
    }
}
