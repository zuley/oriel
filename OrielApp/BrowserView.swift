import AppKit
import WebKit

@MainActor
final class BrowserView: NSView, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSTextFieldDelegate {
    private static let toolbarHeight: CGFloat = 30
    var onTitleChange: (() -> Void)?
    private let webView: WKWebView, bookmarks: BrowserBookmarks, defaults: UserDefaults, downloadFolder: URL?, revealDownload: (URL) -> Void
    private let backButton = ToolbarButton(), forwardButton = ToolbarButton(), reloadButton = ToolbarButton(), menuButton = ToolbarButton()
    private let addressPill = AddressPill(), addressField = AddressField(), secureIcon = NSImageView(), divider = NSView(), progressBar = NSView()
    private var addressEditing = false, typedAddress = "", pageEditing = false
    private var crashReloads: Int? = 0
    private let scriptHandler = EditingScriptHandler()
    private var observations: [NSKeyValueObservation] = [], downloads: [ObjectIdentifier: (download: WKDownload, file: BrowserDownloadFile?)] = [:]
    private var errorURL: URL?, reportedTitle = "", isDisposed = false, userAgent: BrowserUserAgent

    override var isFlipped: Bool { true }
    var pageTitle: String { (webView.title?.isEmpty == false ? webView.title : nil) ?? webView.url?.host ?? BrowserPages.startTitle }
    var webProcessID: pid_t? {
        webView.responds(to: NSSelectorFromString("_webProcessIdentifier"))
            ? (webView.value(forKey: "_webProcessIdentifier") as? NSNumber).flatMap { $0.int32Value > 0 ? pid_t($0.int32Value) : nil } : nil
    }
    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }
    var isEditingAddress: Bool { (window?.firstResponder as? NSTextView)?.delegate === addressField }
    var hasEditingFocus: Bool { isEditingAddress || pageEditing }

    init(frame: NSRect, bookmarks: BrowserBookmarks = .shared, defaults: UserDefaults = .standard,
         downloadFolder: URL? = nil, revealDownload: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.bookmarks = bookmarks; self.defaults = defaults; self.downloadFolder = downloadFolder; self.revealDownload = revealDownload
        userAgent = BrowserUserAgent.load(from: defaults)
        let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .default()
        cfg.userContentController.addUserScript(WKUserScript(source: EditingScriptHandler.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController.add(scriptHandler, name: EditingScriptHandler.name)
        webView = WKWebView(frame: .zero, configuration: cfg); super.init(frame: frame); wantsLayer = true
        for (btn, act) in [(backButton, #selector(goBack)), (forwardButton, #selector(goForward)), (reloadButton, #selector(reloadPressed)), (menuButton, #selector(showMenu))] {
            btn.imagePosition = .imageOnly; btn.isBordered = false; btn.contentTintColor = ChromePalette.ink; btn.target = self; btn.action = act; addSubview(btn)
        }
        addSubview(addressPill); addressPill.onFocusRequest = { [weak self] in self?.focusAddress() }
        addressField.font = .systemFont(ofSize: 12); addressField.isBordered = false; addressField.isBezeled = false; addressField.cell?.isScrollable = true
        addressField.drawsBackground = false; addressField.textColor = ChromePalette.ink; addressField.focusRingType = .none
        addressField.lineBreakMode = .byTruncatingTail; addressField.usesSingleLineMode = true; addressField.alignment = .center
        addressField.delegate = self; addressField.target = self; addressField.action = #selector(submitAddress)
        addressField.onWillFocus = { [weak self] in self?.beginAddressEditing() }; addressPill.addSubview(addressField)
        secureIcon.contentTintColor = OrielPalette.secondary; secureIcon.imageScaling = .scaleNone; secureIcon.isHidden = true; addressPill.addSubview(secureIcon)
        divider.wantsLayer = true; addSubview(divider); progressBar.wantsLayer = true; progressBar.isHidden = true; addSubview(progressBar); refreshAppearance()
        scriptHandler.onChange = { [weak self] in self?.pageEditing = $0 }
        webView.navigationDelegate = self; webView.uiDelegate = self; webView.allowsMagnification = true; webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = userAgent.string; addSubview(webView)
        func watch<V>(_ kp: KeyPath<WKWebView, V>) -> NSKeyValueObservation { webView.observe(kp, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshState() } } }
        observations = [watch(\.title), watch(\.url), watch(\.canGoBack), watch(\.canGoForward), watch(\.isLoading), watch(\.estimatedProgress)]
        relocalize(); NotificationCenter.default.addObserver(self, selector: #selector(relocalize), name: .orielLanguageDidChange, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func relocalize() {
        for (b, s, k) in [(backButton, "chevron.left", "后退"), (forwardButton, "chevron.right", "前进"), (reloadButton, "arrow.clockwise", "刷新"), (menuButton, "ellipsis", "更多")] {
            b.image = NSImage.orielSymbol(s, L(k)); b.toolTip = L(k); b.setAccessibilityLabel(L(k))
        }
        addressField.placeholderString = L("搜索或输入网址"); addressField.setAccessibilityLabel(L("地址栏"))
        secureIcon.image = NSImage.orielSymbol("lock.fill", L("安全连接"), size: 9)
        if webView.url?.scheme?.lowercased() == "about" { showStartPage() }
        refreshState()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }
    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = OrielPalette.surface.cgColor; divider.layer?.backgroundColor = ChromePalette.divider.cgColor
            progressBar.layer?.backgroundColor = OrielPalette.accent.cgColor
        }
        addressPill.refreshAppearance(); [backButton, forwardButton, reloadButton, menuButton].forEach { $0.refreshAppearance() }
    }

    override func layout() {
        super.layout(); let h = Self.toolbarHeight, w = bounds.width; var x: CGFloat = 3
        for (btn, vis) in [(backButton, w >= 200), (forwardButton, w >= 200), (reloadButton, w >= 150)] {
            btn.isHidden = !vis; if vis { btn.frame = NSRect(x: x, y: 3, width: 24, height: 24); x += 24 }
        }
        let menuX = max(x, w - 27); menuButton.frame = NSRect(x: menuX, y: 3, width: 24, height: 24)
        addressPill.frame = NSRect(x: x + 2, y: 4, width: max(0, menuX - x - 4), height: 22); layoutAddress()
        divider.frame = NSRect(x: 0, y: h - 1, width: w, height: 1); webView.frame = NSRect(x: 0, y: h, width: w, height: max(0, bounds.height - h)); layoutProgress()
    }

    private func layoutAddress() {
        let w = addressPill.bounds.width, ph = addressPill.bounds.height
        secureIcon.isHidden = addressEditing || w < 120 || !BrowserAddress.isSecure(webView.url)
        secureIcon.frame = NSRect(x: 8, y: (ph - 12) / 2, width: 12, height: 12)
        let lead: CGFloat = addressEditing ? 6 : (w >= 120 ? 22 : 6), th = min(ph, ceil(addressField.cell?.cellSize.height ?? ph))
        addressField.frame = NSRect(x: lead, y: (ph - th) / 2, width: max(0, w - lead - 6), height: th)
    }

    private func beginAddressEditing() {
        addressEditing = true; typedAddress = BrowserAddress.display(webView.url); addressField.stringValue = typedAddress
        addressField.alignment = .left; addressField.textColor = ChromePalette.ink; addressPill.isFocused = true; layoutAddress()
    }
    private func updateAddress() {
        guard !addressEditing else { return }; addressField.stringValue = BrowserAddress.compact(webView.url)
        addressField.alignment = .center; addressField.textColor = OrielPalette.secondary; addressPill.isFocused = false; layoutAddress()
    }
    func controlTextDidChange(_ n: Notification) { typedAddress = (n.userInfo?["NSFieldEditor"] as? NSText)?.string ?? addressField.stringValue }
    func controlTextDidEndEditing(_ n: Notification) { if addressEditing { addressEditing = false; updateAddress() } }

    private func layoutProgress() {
        progressBar.frame = NSRect(x: 0, y: Self.toolbarHeight - 2, width: bounds.width * (webView.isLoading ? max(0.08, webView.estimatedProgress) : 0), height: 2)
        progressBar.isHidden = !webView.isLoading
    }

    private func refreshState() {
        guard !isDisposed else { return }
        backButton.isEnabled = webView.canGoBack; forwardButton.isEnabled = webView.canGoForward
        let loading = webView.isLoading, label = loading ? L("停止") : L("刷新")
        reloadButton.image = NSImage.orielSymbol(loading ? "xmark" : "arrow.clockwise", label)
        reloadButton.toolTip = label; reloadButton.setAccessibilityLabel(label); updateAddress(); layoutProgress()
        if reportedTitle != pageTitle { reportedTitle = pageTitle; onTitleChange?() }
    }

    private func beginUserNavigation() { crashReloads = 0; errorURL = nil }
    func load(_ url: URL) { beginUserNavigation(); webView.load(URLRequest(url: url)) }
    func showStartPage() { beginUserNavigation(); webView.loadHTMLString(BrowserPages.start(bookmarks.items), baseURL: nil) }
    func focusAddress() { layoutSubtreeIfNeeded(); window?.makeFirstResponder(addressField) }
    func focusContent() { window?.makeFirstResponder(webView) }
    func pauseMedia() { webView.pauseAllMediaPlayback {} }
    @objc func goBack() { if canGoBack { beginUserNavigation(); webView.goBack() } }
    @objc func goForward() { if canGoForward { beginUserNavigation(); webView.goForward() } }
    @objc func zoomIn() { webView.pageZoom = BrowserZoom.zoomedIn(webView.pageZoom) }
    @objc func zoomOut() { webView.pageZoom = BrowserZoom.zoomedOut(webView.pageZoom) }
    @objc func resetZoom() { webView.pageZoom = BrowserZoom.default }
    func reload() { if let errorURL { load(errorURL) } else if webView.url == nil || webView.url?.scheme == "about" { showStartPage() } else { beginUserNavigation(); webView.reload() } }

    @objc func toggleBookmark() {
        guard let url = webView.url, BrowserAddress.isWebScheme(url) else { NSSound.beep(); return }
        if bookmarks.contains(url) { bookmarks.remove(url) }
        else if !bookmarks.add(title: pageTitle, url: url) { inform(L("无法收藏"), L("收藏夹最多 %@ 项，请先取消一些收藏。", "\(BrowserBookmarks.limit)")) }
    }
    private func inform(_ title: String, _ detail: String) { guard let window else { NSSound.beep(); return }; NSAlert.make(title, detail, buttons: [L("好")]).beginSheetModal(for: window) }

    func dispose() {
        guard !isDisposed else { return }; isDisposed = true; observations.removeAll(); onTitleChange = nil; webView.stopLoading()
        webView.navigationDelegate = nil; webView.uiDelegate = nil; webView.configuration.userContentController.removeScriptMessageHandler(forName: EditingScriptHandler.name)
        scriptHandler.onChange = nil; addressField.delegate = nil
        for e in downloads.values { e.download.delegate = nil; e.download.cancel { [f = e.file] _ in f?.discardStaging() } }
        downloads.removeAll(); webView.removeFromSuperview(); removeFromSuperview()
    }

    @objc private func reloadPressed() { if webView.isLoading { webView.stopLoading() } else { reload() } }
    @objc private func submitAddress() { guard let url = BrowserAddress.resolve(typedAddress) else { NSSound.beep(); return }; load(url); window?.makeFirstResponder(webView) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }; window?.makeFirstResponder(webView); return true
    }

    @objc private func showMenu() {
        let menu = NSMenu(); menu.autoenablesItems = false
        let url = webView.url, isWeb = BrowserAddress.isWebScheme(url), bookmarked = bookmarks.contains(url)
        func cmd(_ title: String, _ action: Selector, enabled: Bool = true, key: String = "") {
            let item = menu.add(title, target: self, action: action, key: key, enabled: enabled); if !key.isEmpty { item.keyEquivalentModifierMask = .command }
        }
        cmd(bookmarked ? L("取消收藏此页") : L("收藏此页"), #selector(toggleBookmark), enabled: isWeb || bookmarked, key: "d")
        let fav = NSMenu(); fav.autoenablesItems = false
        bookmarks.items.forEach { fav.add($0.title, target: self, action: #selector(openBookmark(_:)), object: $0.url, toolTip: $0.url.absoluteString) }
        if bookmarks.items.isEmpty { fav.add(L("暂无收藏")) }
        menu.add(L("收藏夹"), submenu: fav); menu.addItem(.separator())
        let uaMenu = NSMenu(); uaMenu.autoenablesItems = false
        for p in BrowserUserAgent.presets { uaMenu.add(p.title, target: self, action: #selector(selectUserAgent(_:)), object: p, state: p == userAgent ? .on : .off, toolTip: p.string ?? L("WebKit 默认")) }
        uaMenu.addItem(.separator())
        if case .custom(let v) = userAgent { uaMenu.add(L("自定义…"), target: self, action: #selector(editCustomUserAgent), state: .on, toolTip: v) }
        else { uaMenu.add(L("自定义…"), target: self, action: #selector(editCustomUserAgent)) }
        menu.add("User Agent（\(userAgent.title)）", submenu: uaMenu); menu.addItem(.separator())
        cmd(L("放大"), #selector(zoomIn), key: "="); cmd(L("缩小"), #selector(zoomOut), key: "-")
        cmd(L("实际大小（%@）", "\(Int((webView.pageZoom * 100).rounded()))%"), #selector(resetZoom), key: "0"); menu.addItem(.separator())
        cmd(L("在默认浏览器中打开"), #selector(openExternally), enabled: isWeb); cmd(L("拷贝链接"), #selector(copyLink), enabled: isWeb)
        menu.addItem(.separator()); cmd(L("清除浏览数据…"), #selector(clearBrowsingData))
        menu.popUp(positioning: nil, at: NSPoint(x: menuButton.frame.minX, y: menuButton.frame.maxY + 2), in: self)
    }

    @objc private func openBookmark(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { load(url) } }
    @objc private func selectUserAgent(_ sender: NSMenuItem) { if let ua = sender.representedObject as? BrowserUserAgent { apply(ua) } }
    private func apply(_ agent: BrowserUserAgent) { guard agent != userAgent else { return }; userAgent = agent; agent.save(to: defaults); webView.customUserAgent = agent.string; if webView.url != nil { reload() } }

    @objc private func editCustomUserAgent() {
        guard let window else { return }
        let field = ValidatedField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = BrowserUserAgent.iPhone.string; field.setAccessibilityLabel("User Agent")
        field.validate = { BrowserUserAgent.validatedCustom($0) != nil }
        if case .custom(let v) = userAgent { field.stringValue = v }
        let alert = NSAlert.make(L("自定义 User Agent"), L("单行文本，最多 %@ 个字符。保存后当前页面会重新加载。", "\(BrowserUserAgent.customLimit)"), buttons: [L("保存"), L("取消")], accessory: field)
        field.saveButton = alert.buttons[0]; field.delegate = field; field.saveButton?.isEnabled = field.validate(field.stringValue); alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self, field] in if $0 == .alertFirstButtonReturn, let ua = BrowserUserAgent.validatedCustom(field.stringValue) { self?.apply(ua) } }
    }

    @objc private func openExternally() { if let url = webView.url { NSWorkspace.shared.open(url) } }
    @objc private func copyLink() { guard let url = webView.url else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string) }
    @objc private func clearBrowsingData() {
        guard let window else { return }
        NSAlert.make(L("清除浏览数据？"), L("将清除所有小窗中浏览器的登录状态、Cookie 和缓存，收藏夹不受影响。"), buttons: [L("清除"), L("取消")]).beginSheetModal(for: window) {
            if $0 == .alertFirstButtonReturn { WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {} }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = userAgent.usesMobileContent ? .mobile : .desktop
        guard let url = action.request.url else { return (.cancel, preferences) }
        if action.shouldPerformDownload { return (.download, preferences) }
        switch url.scheme?.lowercased() {
        case "http", "https", "about", "blob":
            if action.targetFrame?.isMainFrame == true, [.linkActivated, .formSubmitted, .formResubmitted, .backForward].contains(action.navigationType) { beginUserNavigation() }
            return (.allow, preferences)
        case "data": return (action.targetFrame?.isMainFrame == false ? .allow : .cancel, preferences)
        default: if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }; return (.cancel, preferences)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy { response.canShowMIMEType ? .allow : .download }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { receive(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { receive(download) }
    private func receive(_ download: WKDownload) { guard !isDisposed else { download.cancel { _ in }; return }; downloads[ObjectIdentifier(download)] = (download, nil); download.delegate = self }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { pageEditing = false }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { showFailure(error, in: webView) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { showFailure(error, in: webView) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageEditing = false; guard !isDisposed, let reloads = crashReloads else { return }
        if reloads < 2 { crashReloads = reloads + 1; webView.reload(); return }
        crashReloads = nil; errorURL = webView.url; webView.loadHTMLString(BrowserPages.failure(url: errorURL, message: L("网页反复崩溃，已停止自动重新加载。")), baseURL: errorURL)
    }

    private func showFailure(_ error: Error, in webView: WKWebView) {
        guard !isDisposed, crashReloads != nil else { return }; let e = error as NSError
        if (e.domain == WKError.errorDomain && e.code == WKError.webContentProcessTerminated.rawValue) || (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled)
            || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        errorURL = e.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url
        webView.loadHTMLString(BrowserPages.failure(url: errorURL, message: e.localizedDescription), baseURL: errorURL)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { if action.navigationType == .linkActivated { beginUserNavigation() }; webView.load(action.request) }; return nil
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async { _ = await present(message, host: frame.request.url?.host, confirming: false) }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { await present(message, host: frame.request.url?.host, confirming: true) }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let window else { return nil }; let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); field.stringValue = defaultText ?? ""
        let alert = NSAlert.make(frame.request.url?.host ?? L("网页"), prompt, buttons: [L("好"), L("取消")], accessory: field); alert.window.initialFirstResponder = field
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? field.stringValue : nil
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window else { return nil }; let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection; p.canChooseDirectories = parameters.allowsDirectories; p.canChooseFiles = true
        return await p.beginSheetModal(for: window) == .OK ? p.urls : nil
    }
    private func present(_ message: String, host: String?, confirming: Bool) async -> Bool {
        guard let window else { return false }
        return await NSAlert.make(host ?? L("网页"), message, buttons: confirming ? [L("好"), L("取消")] : [L("好")]).beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let id = ObjectIdentifier(download); guard !isDisposed, downloads[id] != nil else { completionHandler(nil); return }
        do {
            let folder = try downloadFolder ?? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let file = try BrowserDownloadFile(in: folder, suggestedFilename: suggestedFilename); downloads[id]?.file = file; completionHandler(file.temporaryURL)
        } catch { downloads.removeValue(forKey: id); completionHandler(nil); inform(L("下载失败"), error.localizedDescription) }
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download))?.file else { return }; defer { file.discardStaging() }
        do { revealDownload(try file.publish()) } catch { inform(L("下载失败"), L("%@：%@", file.filename, error.localizedDescription)) }
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }; entry.file?.discardStaging()
        inform(L("下载失败"), entry.file.map { L("%@：%@", $0.filename, error.localizedDescription) } ?? error.localizedDescription)
    }
}

@MainActor private final class AddressPill: NSView {
    var isFocused = false { didSet { refreshAppearance() } }
    var onFocusRequest: (() -> Void)?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = 8; layer?.cornerCurve = .continuous; refreshAppearance() }
    required init?(coder: NSCoder) { nil }
    override func mouseDown(with event: NSEvent) { onFocusRequest?() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }
    func refreshAppearance() { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = (isFocused ? OrielPalette.surface : OrielPalette.field).cgColor; layer?.borderWidth = isFocused ? 1.5 : 0; layer?.borderColor = OrielPalette.accent.cgColor } }
}

@MainActor private final class AddressField: NSTextField {
    var onWillFocus: (() -> Void)?
    override func mouseDown(with e: NSEvent) { let ed = currentEditor() != nil; super.mouseDown(with: e); if !ed { currentEditor()?.selectAll(nil) } }
    override func becomeFirstResponder() -> Bool { onWillFocus?(); let ok = super.becomeFirstResponder(); if ok { currentEditor()?.selectAll(nil) }; return ok }
}

@MainActor private final class ToolbarButton: NSButton {
    private var tracking: NSTrackingArea?, isHovered = false
    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.3; if !isEnabled { isHovered = false; refreshAppearance() } } }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = 6; layer?.cornerCurve = .continuous }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]) }
    override func mouseEntered(with e: NSEvent) { if isEnabled { isHovered = true; refreshAppearance() } }
    override func mouseExited(with e: NSEvent) { isHovered = false; refreshAppearance() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }
    func refreshAppearance() { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = isHovered ? ChromePalette.hover.cgColor : nil } }
}

@MainActor private final class EditingScriptHandler: NSObject, WKScriptMessageHandler {
    static let name = "orielEditing", script = "(function(){function e(t){return!!t&&(t.isContentEditable||t.tagName==='TEXTAREA'||t.tagName==='SELECT'||(t.tagName==='INPUT'&&!['button','checkbox','radio','submit','reset','image','file','range','color'].includes((t.type||'').toLowerCase())))}function r(v){window.webkit.messageHandlers.orielEditing.postMessage(v)}document.addEventListener('focusin',function(ev){r(e(ev.target))},true);document.addEventListener('focusout',function(){r(false)},true)})();"
    var onChange: ((Bool) -> Void)?
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) { onChange?(message.body as? Bool ?? false) }
}
