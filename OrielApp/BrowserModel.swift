import Darwin
import Foundation

enum BrowserAddress {
    static let searchTemplate = "https://www.bing.com/search?q="
    static func isWebScheme(_ url: URL?) -> Bool { ["http", "https"].contains(url?.scheme?.lowercased()) }
    static func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines); guard !text.isEmpty else { return nil }
        if text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
            if let r = text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:(//)?", options: .regularExpression) {
                let prefix = text[r]
                if prefix.hasSuffix("//") || text[r.upperBound...].first?.isNumber != true {
                    let scheme = prefix.prefix { $0 != ":" }.lowercased()
                    guard ["http", "https"].contains(scheme), let url = URL(string: text), url.host?.isEmpty == false else { return nil }; return url
                }
            }
            let auth = text.prefix { !"/?#".contains($0) }
            if auth.range(of: "^(localhost|[\\w-]+(\\.[\\w-]+)+|\\[[0-9A-Fa-f:]+\\])(:[0-9]{1,5})?$", options: .regularExpression) != nil {
                let local = text.lowercased().hasPrefix("localhost") || text.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3}){3}([:/?#]|$)", options: .regularExpression) != nil
                if let url = URL(string: (local ? "http://" : "https://") + text), url.host?.isEmpty == false { return url }
            }
        }
        return search(text)
    }
    static func search(_ query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed; allowed.remove(charactersIn: "&+=#?/:;")
        return query.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: searchTemplate + $0) }
    }
    static func display(_ url: URL?) -> String { guard let url, url.scheme != "about" else { return "" }; return url.absoluteString }
    static func compact(_ url: URL?) -> String {
        guard let url, url.scheme != "about" else { return "" }
        guard isWebScheme(url), let host = url.host, !host.isEmpty else { return url.absoluteString }
        return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    enum ConnectionIndicator { case secure, insecure }
    static func connectionIndicator(for url: URL?, hasServerTrust: Bool, hasOnlySecureContent: Bool) -> ConnectionIndicator? {
        switch url?.scheme?.lowercased() {
        case "http": .insecure
        case "https" where hasServerTrust: hasOnlySecureContent ? .secure : .insecure
        default: nil
        }
    }
}

enum BrowserZoom {
    static let steps: [Double] = [0.5, 0.67, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3], `default` = 1.0
    static func zoomedIn(_ v: Double) -> Double { steps.first { $0 > v + 0.001 } ?? steps.last! }
    static func zoomedOut(_ v: Double) -> Double { steps.last { $0 < v - 0.001 } ?? steps[0] }
}

enum BrowserUserAgent: Equatable {
    case iPhone, iPad, safari, chrome, custom(String)
    static let presets: [BrowserUserAgent] = [.iPhone, .iPad, .safari, .chrome], `default` = Self.iPhone, customLimit = 512
    private static let storageKey = "browser.userAgent", legacyMobileKey = "browser.mobileSites"
    private var meta: (key: String, title: String, ua: String?) {
        switch self {
        case .iPhone: ("iphone", "iPhone", "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1")
        case .iPad: ("ipad", "iPad", "Mozilla/5.0 (iPad; CPU OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1")
        case .safari: ("safari", "Mac Safari", nil)
        case .chrome: ("chrome", "Mac Chrome", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36")
        case .custom(let v): ("custom:" + v, L("自定义"), v)
        }
    }
    var title: String { meta.title }
    var string: String? { meta.ua }
    var usesMobileContent: Bool { self == .iPhone }
    static func validatedCustom(_ text: String) -> BrowserUserAgent? {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty, v.count <= customLimit, !v.contains(where: { $0.isNewline || $0.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }) else { return nil }; return .custom(v)
    }
    static func load(from defaults: UserDefaults) -> BrowserUserAgent {
        if let s = defaults.string(forKey: storageKey) { return presets.first { $0.meta.key == s } ?? (s.hasPrefix("custom:") ? validatedCustom(String(s.dropFirst(7))) ?? .default : .default) }
        return (defaults.object(forKey: legacyMobileKey) as? Bool).map { $0 ? .iPhone : .safari } ?? .default
    }
    func save(to defaults: UserDefaults) { defaults.set(meta.key, forKey: Self.storageKey) }
}

struct BrowserBookmark: Codable, Equatable, Identifiable {
    var title: String, url: URL
    var id: String { url.absoluteString }
    static var suggestions: [BrowserBookmark] {
        [(L("必应"), "https://www.bing.com"), (L("百度"), "https://www.baidu.com"), ("GitHub", "https://github.com"), (L("维基百科"), "https://www.wikipedia.org")]
            .compactMap { t, a in URL(string: a).map { BrowserBookmark(title: t, url: $0) } }
    }
}

extension Notification.Name { static let orielBrowserBookmarksDidChange = Notification.Name("orielBrowserBookmarksDidChange") }

@MainActor
final class BrowserBookmarks {
    static let shared = BrowserBookmarks(), limit = 30
    private let defaults: UserDefaults, key = "browser.bookmarks"
    private(set) var items: [BrowserBookmark]
    init(defaults: UserDefaults = .standard) { self.defaults = defaults; items = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([BrowserBookmark].self, from: $0) } ?? [] }
    func contains(_ url: URL?) -> Bool { url.map { u in items.contains { $0.url == u } } ?? false }
    @discardableResult func add(title: String, url: URL) -> Bool {
        guard BrowserAddress.isWebScheme(url), !contains(url), items.count < Self.limit else { return false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        items.insert(BrowserBookmark(title: name.isEmpty ? (url.host ?? url.absoluteString) : name, url: url), at: 0); save(); return true
    }
    func remove(_ url: URL) { guard contains(url) else { return }; items.removeAll { $0.url == url }; save() }
    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key) }
        NotificationCenter.default.post(name: .orielBrowserBookmarksDidChange, object: self)
    }
}

enum BrowserPages {
    static var startTitle: String { L("新页签") }
    private static let tints = [("#C2624E", "#A63C2C"), ("#7089A6", "#4E6A87"), ("#6E9284", "#4D7466"), ("#A98363", "#86634A"), ("#8B7E9F", "#6C5F85"), ("#5F8C8F", "#447073")]
    static func start(_ bookmarks: [BrowserBookmark]) -> String {
        let list = bookmarks.isEmpty ? BrowserBookmark.suggestions : bookmarks
        let tiles = list.map { item -> String in
            let name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let letter = "<span class=\"letter\" style=\"background:\(tint(for: item.url.host ?? item.url.absoluteString))\">\(escape(name.first.map { String($0).uppercased() } ?? "·"))</span>"
            var icon = ""
            if BrowserAddress.isWebScheme(item.url), let host = item.url.host, let scheme = item.url.scheme {
                let origin = scheme + "://" + host + (item.url.port.map { ":\($0)" } ?? "")
                icon = "<img alt=\"\" src=\"\(escape(origin + "/apple-touch-icon.png"))\" onload=\"this.parentNode.classList.add('loaded')\" onerror=\"if(this.dataset.next){this.remove()}else{this.dataset.next='1';this.src='\(escape(origin + "/favicon.ico"))'}\">"
            }
            return "<a href=\"\(escape(item.url.absoluteString))\"\(name.count > 6 ? " title=\"\(escape(name))\"" : "")><i class=\"tile\">\(icon)\(letter)</i><span>\(escape(name))</span></a>"
        }.joined()
        return page(title: startTitle, body: "<h1 class=\"label\">\(bookmarks.isEmpty ? L("常用网站") : L("收藏夹"))</h1><div class=\"desktop\">\(tiles)</div>")
    }
    private static func tint(for host: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325; for b in host.lowercased().utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        let p = tints[Int(h % UInt64(tints.count))]; return "linear-gradient(160deg, \(p.0), \(p.1))"
    }
    static func failure(url: URL?, message: String) -> String {
        let retry = url.map { L(#"<a class="retry" href="%@"><span>重试</span></a>"#, escape($0.absoluteString)) } ?? ""
        return page(title: L("无法打开网页"), body: L(#"<h1>无法打开网页</h1><p>%@</p>%@"#, escape(message), retry))
    }
    /// Own copy for the failures people actually hit; anything else keeps the system description.
    static func failureMessage(for error: Error) -> String {
        let e = error as NSError; guard e.domain == NSURLErrorDomain else { return e.localizedDescription }
        switch e.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: return L("未连接到互联网，请检查网络后重试。")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return L("找不到该网站的服务器，请检查网址是否正确。")
        case NSURLErrorTimedOut: return L("连接超时，网站响应过慢或暂时无法访问。")
        case NSURLErrorCannotConnectToHost: return L("无法连接到服务器，请稍后重试。")
        case NSURLErrorNetworkConnectionLost: return L("网络连接已中断，请重试。")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
            return L("无法建立安全连接，网站证书可能无效或已过期。")
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return L("该网站不支持安全连接（HTTPS），已阻止打开。")
        default: return e.localizedDescription
        }
    }
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    private static func page(title: String, body: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>\(escape(title))</title><meta name="viewport" content="width=device-width, initial-scale=1"><style>
        \(OrielPalette.browserCSS)
        body{margin:0;padding:12px;font:13px -apple-system,"PingFang SC",sans-serif;color:var(--oriel-ink);background:var(--oriel-canvas)}
        h1{margin:4px 0 10px;font-size:14px;font-weight:600}h1.label{margin:4px 0 14px;font-size:11px;font-weight:600;letter-spacing:.08em;text-align:center;color:var(--oriel-muted)}
        p{margin:0 0 12px;color:var(--oriel-muted);word-break:break-word}a{color:inherit;text-decoration:none}a:focus-visible{outline:2px solid var(--oriel-accent);outline-offset:2px}
        ::selection{background:var(--oriel-highlight);color:var(--oriel-ink)}.desktop{display:grid;grid-template-columns:repeat(auto-fill,minmax(62px,1fr));gap:14px 4px;align-content:start}
        .desktop a{display:flex;flex-direction:column;align-items:center;gap:6px;padding:2px;border-radius:9px}
        .desktop a i{position:relative;display:flex;align-items:center;justify-content:center;width:46px;height:46px;border-radius:12px;overflow:hidden;font-style:normal;box-shadow:0 1px 2px rgba(54,54,54,.16),inset 0 1px 0 rgba(255,255,255,.18);transition:transform .15s ease,box-shadow .15s ease}
        .desktop a i img{display:none;width:100%;height:100%;object-fit:contain}.desktop a i.loaded{background:#fff;box-shadow:0 1px 2px rgba(54,54,54,.18),0 0 0 .5px rgba(54,54,54,.08)}
        @media(prefers-color-scheme:dark){.desktop a i{box-shadow:0 1px 3px rgba(0,0,0,.45),inset 0 1px 0 rgba(255,255,255,.12)}.desktop a i.loaded{background:rgba(255,255,255,.92);box-shadow:0 1px 3px rgba(0,0,0,.45)}.desktop a:hover i,.desktop a:active i{box-shadow:0 3px 8px rgba(0,0,0,.55),inset 0 1px 0 rgba(255,255,255,.16)}}
        .desktop a i.loaded img{display:block}.desktop a i.loaded .letter{display:none}
        .desktop a i .letter{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;font-size:19px;font-weight:600;color:rgba(255,255,255,.95)}
        .desktop a:hover i,.desktop a:active i{transform:translateY(-1px);box-shadow:0 3px 7px rgba(54,54,54,.22),inset 0 1px 0 rgba(255,255,255,.22)}
        .desktop a:focus-visible{outline:none}.desktop a:focus-visible i{outline:2px solid var(--oriel-accent);outline-offset:2px}
        .desktop a span{max-width: 6em;font-size:10.5px;line-height:1.3;text-align:center;color:var(--oriel-ink);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        a.retry{display:flex;align-items:center;justify-content:center;padding:7px 8px;border-radius:6px;background:var(--oriel-field)}a.retry:hover,a.retry:active{background:var(--oriel-selection)}
        </style></head><body>\(body)</body></html>
        """
    }
}

enum BrowserDownloadProgress {
    /// Combined fraction of the running downloads; nil while any of them has no known size yet.
    static func fraction(_ parts: [(completed: Int64, total: Int64)]) -> Double? {
        guard !parts.isEmpty, parts.allSatisfy({ $0.total > 0 }) else { return nil }
        let total = parts.reduce(Int64(0)) { $0 + $1.total }, done = parts.reduce(Int64(0)) { $0 + min(max(0, $1.completed), $1.total) }
        return min(1, Double(done) / Double(total))
    }
    /// "42%" when the size is known, otherwise the bytes received so far.
    static func label(completed: Int64, total: Int64) -> String {
        guard total > 0 else { return ByteCountFormatter.string(fromByteCount: max(0, completed), countStyle: .file) }
        return "\(Int((Double(min(max(0, completed), total)) / Double(total) * 100).rounded(.down)))%"
    }
}

struct BrowserDownloadFile {
    let temporaryURL: URL, filename: String
    private let folder: URL, staging: URL
    init(in folder: URL, suggestedFilename: String) throws {
        self.folder = folder; let c = (suggestedFilename as NSString).lastPathComponent; filename = ["", ".", "..", "/"].contains(c) ? "download" : c
        staging = folder.appending(path: ".oriel-download-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        temporaryURL = staging.appending(path: filename, directoryHint: .notDirectory)
    }
    func publish() throws -> URL {
        let base = (filename as NSString).deletingPathExtension, ext = (filename as NSString).pathExtension; var candidate = filename, index = 0
        while true {
            let dst = folder.appending(path: candidate, directoryHint: .notDirectory)
            if renamex_np(temporaryURL.path, dst.path, UInt32(RENAME_EXCL)) == 0 { return dst }
            let code = errno; guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            index += 1; candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
        }
    }
    func discardStaging() { try? FileManager.default.removeItem(at: staging) }
}
