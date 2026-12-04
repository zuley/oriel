import AppKit
import SwiftUI

@MainActor
final class ManagementState: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case workspace = "工作台", settings = "设置"
        var id: Self { self }
        var icon: String { self == .workspace ? "rectangle.on.rectangle" : "slider.horizontal.3" }
    }
    var onVisibilityChange: ((Bool) -> Void)?
    private var lastWorkspaceVisible = false
    @Published var section: Section = .workspace { didSet { notifyVisibility() } }
    @Published var isPresented = false { didSet { notifyVisibility() } }
    private func notifyVisibility() { let v = isPresented && section == .workspace; if v != lastWorkspaceVisible { lastWorkspaceVisible = v; onVisibilityChange?(v) } }
}

@MainActor
final class ManagementWindow: NSWindowController, NSWindowDelegate {
    let state = ManagementState()
    private weak var model: AppModel?
    init(model: AppModel) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: w); self.model = model
        w.title = "Oriel"; w.backgroundColor = OrielPalette.sidebar; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.titlebarSeparatorStyle = .none
        w.isMovableByWindowBackground = true; w.contentMinSize = NSSize(width: 720, height: 500); w.isReleasedWhenClosed = false; w.center(); w.setFrameAutosaveName("OrielManagement")
        w.contentView = NSHostingView(rootView: ManagementView(model: model, state: state)); w.delegate = self
        state.onVisibilityChange = { [weak model] visible in
            if visible { ResourceSampler.shared.start { [weak model] in (model?.windows ?? []).map { ($0.id, $0.resourceSources) } } } else { ResourceSampler.shared.stop() }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func present(section: ManagementState.Section? = nil) {
        if let section { state.section = section }
        NSApp.setActivationPolicy(.regular); window?.deminiaturize(nil); showWindow(nil); window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); updateVisibility()
    }
    private func updateVisibility() { guard let w = window else { return }; let visible = w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible); if state.isPresented != visible { state.isPresented = visible } }
    func windowDidChangeOcclusionState(_ n: Notification) { updateVisibility() }
    func windowDidDeminiaturize(_ n: Notification) { updateVisibility() }
    func windowDidResignKey(_ n: Notification) { model?.clearWindowHover() }
    func windowWillMiniaturize(_ n: Notification) { state.isPresented = false; model?.clearWindowHover() }
    func windowWillClose(_ n: Notification) { state.isPresented = false; model?.clearWindowHover(); NSApp.setActivationPolicy(.accessory) }
}

struct ManagementView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var model: AppModel
    @ObservedObject var state: ManagementState
    @State private var hoveredSection: ManagementState.Section?
    @State private var hoveredWindow: UUID?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if let url = Bundle.main.url(forResource: "OrielMark", withExtension: "pdf", subdirectory: "Brand"), let img = NSImage(contentsOf: url) {
                        Image(nsImage: img).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
                    }
                    Text("Oriel").font(.system(size: 20, weight: .semibold))
                }.padding(.leading, 10).padding(.top, 40).padding(.bottom, 28)
                VStack(spacing: 2) { ForEach(ManagementState.Section.allCases) { sectionButton($0) } }.padding(.horizontal, 8)
                Spacer(minLength: 0)
                Text(L("关闭主界面，小窗仍可用")).font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).padding(.horizontal, 14).padding(.bottom, 16)
            }.frame(width: 164).frame(maxHeight: .infinity).background(Color(nsColor: OrielPalette.sidebar))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L(state.section.rawValue)).font(.system(size: 22, weight: .semibold))
                        Text(state.section == .workspace ? L10n.plural(model.windows.count, "%@ 个小窗") : L("通用、新小窗默认值与本地数据")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                    }
                    Spacer(minLength: 0)
                    if state.section == .workspace {
                        Button { model.create() } label: { Label(L("新建小窗"), systemImage: "plus").font(.system(size: 12, weight: .medium)) }.buttonStyle(.borderedProminent).tint(OrielPalette.tint)
                    }
                }.padding(.bottom, 24)
                Group { if state.section == .workspace { workspace } else { ManagementSettingsView(settings: model.preferences, model: model) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.padding(.top, 40).padding(.horizontal, 28).padding(.bottom, 22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color(nsColor: OrielPalette.background))
        }.foregroundStyle(OrielPalette.text).background(Color(nsColor: OrielPalette.background)).ignoresSafeArea()
    }

    private func sectionButton(_ section: ManagementState.Section) -> some View {
        let selected = section == state.section
        let fill: Color = selected ? Color(nsColor: OrielPalette.selection) : (hoveredSection == section ? Color(nsColor: OrielPalette.hover).opacity(0.6) : .clear)
        return Button { state.section = section } label: {
            HStack(spacing: 9) {
                Image(systemName: section.icon).font(.system(size: 12, weight: .medium)).frame(width: 16).foregroundStyle(selected ? OrielPalette.tint : OrielPalette.mutedText)
                Text(L(section.rawValue)).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(selected ? OrielPalette.text : OrielPalette.mutedText)
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 34).background(fill, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { if $0 { hoveredSection = section } else if hoveredSection == section { hoveredSection = nil } }
            .animation(.easeOut(duration: 0.12), value: hoveredSection).animation(.easeOut(duration: 0.12), value: selected).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var workspace: some View {
        Group {
            if model.windows.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "rectangle.on.rectangle").font(.system(size: 26, weight: .light)).foregroundStyle(OrielPalette.mutedText)
                    Text(L("还没有小窗")).font(.system(size: 15, weight: .medium))
                    Text(L("创建小窗后，在小窗中添加和使用内容。")).font(.system(size: 12)).foregroundStyle(OrielPalette.mutedText).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { vp in
                    ScrollView([.vertical, .horizontal]) {
                        ThumbnailFlowLayout(spacing: 26, wrapWidth: vp.size.width) {
                            ForEach(model.windows) { w in
                                ManagedWindowThumbnail(window: w, isPresented: state.isPresented, viewportSize: vp.size, highlighted: hoveredWindow == w.id)
                                    .contentShape(Rectangle())
                                    .onHover { inside in if inside { hoveredWindow = w.id } else if hoveredWindow == w.id { hoveredWindow = nil }; model.hoverWindow(w.id, inside: inside) }
                                    .onDisappear { if hoveredWindow == w.id { hoveredWindow = nil }; model.hoverWindow(w.id, inside: false) }
                            }
                        }.padding(.vertical, 10).padding(.horizontal, 8).frame(minWidth: vp.size.width, minHeight: vp.size.height, alignment: .topLeading)
                    }.coordinateSpace(name: "thumbnailViewport")
                }
            }
        }.font(.system(size: 12)).onReceive(NotificationCenter.default.publisher(for: .orielAppearanceDidChange)) { _ in
            guard state.isPresented else { return }; DispatchQueue.main.async { model.windows.forEach { $0.refreshThumbnail() } }
        }.onDisappear { model.clearWindowHover() }
    }
}

private struct ThumbnailFlowLayout: Layout {
    let spacing: CGFloat, wrapWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = arrange(subviews); return CGSize(width: max(proposal.width ?? 0, r.size.width), height: r.size.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (sub, p) in zip(subviews, arrange(subviews).positions) { sub.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func arrange(_ subviews: Subviews) -> (positions: [CGPoint], size: CGSize) {
        var pos: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified); if x > 0 && x + sz.width > max(wrapWidth, 1) { y += rowH + spacing; x = 0; rowH = 0 }
            pos.append(CGPoint(x: x, y: y)); widest = max(widest, x + sz.width); x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
        return (pos, CGSize(width: max(wrapWidth, widest), height: y + rowH))
    }
}

private struct ManagedWindowThumbnail: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var window: MiniWindowSession
    @ObservedObject private var sampler = ResourceSampler.shared
    let isPresented: Bool, viewportSize: CGSize, highlighted: Bool
    private var usage: WindowResourceUsage { sampler.windows[window.id] ?? WindowResourceUsage() }
    private let refresh = Timer.publish(every: 5, on: .main, in: .common).autoconnect(), thumbHeight: CGFloat = 240
    @State private var isInViewport = false
    @State private var closing = false
    @State private var renaming = false
    @State private var nameDraft = ""

    var body: some View {
        if let s = window.snapshot {
            let w = thumbHeight * max(s.frame.width, 1) / max(s.frame.height, 1), shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            VStack(alignment: .leading, spacing: 7) {
                Button { window.showFromWorkspace() } label: {
                    ZStack { Color(nsColor: OrielPalette.surface); if let img = window.thumbnail { Image(nsImage: img).resizable().interpolation(.high).scaledToFit() } }
                        .frame(width: w, height: thumbHeight).clipShape(shape)
                        .overlay { shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: highlighted ? 0 : 0.5) }
                        .overlay { shape.strokeBorder(OrielPalette.tint, lineWidth: 2).opacity(highlighted ? 1 : 0) }
                        .shadow(color: .black.opacity(highlighted ? 0.16 : 0.08), radius: highlighted ? 12 : 8, x: 0, y: highlighted ? 5 : 3)
                        .animation(.easeOut(duration: 0.14), value: highlighted)
                }.buttonStyle(.plain).contentShape(Rectangle())
                    .help(s.isVisible ? window.name : L("%@ · 已隐藏", window.name)).accessibilityLabel(s.isVisible ? window.name : L("%@，已隐藏", window.name))
                    .contextMenu {
                        Button(s.isVisible ? L("隐藏") : L("显示")) { if s.isVisible { window.hide() } else { window.showFromWorkspace() } }
                        Button(L("重命名")) { nameDraft = window.name; renaming = true }; Divider(); Button(L("关闭"), role: .destructive) { closing = true }
                    }
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .named("thumbnailViewport")).intersects(CGRect(origin: .zero, size: viewportSize)) }
                        action: { isInViewport = $0; if $0 && isPresented { window.refreshThumbnail() } }
                    .onReceive(refresh) { _ in if isPresented && isInViewport { window.refreshThumbnail() } }
                    .onChange(of: isPresented) { _, v in if v && isInViewport { window.refreshThumbnail() } }
                    .alert(L("关闭%@？", window.name), isPresented: $closing) {
                        Button(L("取消"), role: .cancel) {}; Button(L("关闭"), role: .destructive) { window.close(endingJobs: true) }
                    } message: { Text((CloseGuard.message(busy: window.busyTerminalTitles).map { $0 + "\n\n" } ?? "") + L("将关闭此窗口的所有页签并结束其中的终端会话，其他小窗不受影响。")) }
                    .alert(L("重命名小窗"), isPresented: $renaming) {
                        TextField(L("窗口名称"), text: $nameDraft).accessibilityLabel(L("窗口名称")); Button(L("取消"), role: .cancel) {}
                        Button(L("保存")) { window.rename(nameDraft) }.disabled(MiniWindowSession.validatedName(nameDraft) == nil)
                    } message: { Text(L("最多 32 个字")) }
                HStack(spacing: 10) {
                    if usage.isEmpty { Text("—") }
                    else { HStack(spacing: 3) { Image(systemName: "memorychip").font(.system(size: 8)); Text(usage.memoryText) }; HStack(spacing: 3) { Image(systemName: "cpu").font(.system(size: 8)); Text(usage.cpuText) } }
                }.font(.system(size: 10, design: .monospaced)).foregroundStyle(OrielPalette.mutedText).lineLimit(1).help(usage.helpText)
                    .accessibilityElement(children: .ignore).accessibilityLabel(usage.isEmpty ? L("没有单独统计的资源占用") : L("内存 %@，CPU %@", usage.memoryText, usage.cpuText))
            }.opacity(s.isVisible ? 1 : 0.42)
        }
    }
}

private struct ManagementSettingsView: View {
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
            VStack(alignment: .leading, spacing: 30) {
                group(L("通用")) {
                    pickerRow(L("语言"), selection: Binding(get: { l10n.language }, set: { l10n.setLanguage($0) }), AppLanguage.allCases) { Text($0.displayName).tag($0) }
                    Text(L("切换后立即生效，无需重启。")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText)
                    pickerRow(L("外观"), selection: $settings.appearance, AppAppearance.allCases) { Text($0.displayName).tag($0) }
                    pickerRow(L("行情配色"), selection: $settings.stockColorScheme, StockColorScheme.allCases) { Text(L($0.rawValue)).tag($0) }
                    Toggle(L("启动时打开主界面"), isOn: $settings.openAtLaunch).toggleStyle(.checkbox).tint(OrielPalette.tint)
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
                                .labelsHidden().frame(maxWidth: 240).accessibilityLabel(L("应用默认设置的目标小窗")); Spacer(minLength: 0)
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
            }.frame(maxWidth: 560, alignment: .leading).padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading)
        }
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
        labeled(title) { Picker(title, selection: selection) { ForEach(items) { item($0) } }.labelsHidden().frame(maxWidth: 200).accessibilityLabel(title) }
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
