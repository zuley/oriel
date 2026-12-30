import Foundation

enum CloseGuard {
    struct Activity: Identifiable, Equatable {
        enum ID: Hashable { case terminal(pid_t), download(UUID) }
        let id: ID
        let title: String
    }
    enum Decision: Equatable {
        case allow, cancel
        case confirm(Confirmation, Set<Activity.ID>)
    }
    /// What the close / quit confirmation shows: sheet title, explanation and the destructive button.
    struct Confirmation: Equatable { let title: String, message: String, button: String }
    enum Intent {
        case closing, quitting
        var action: String { self == .closing ? L("关闭会") : L("退出 Oriel 会") }
        var endButton: String { self == .closing ? L("结束并关闭") : L("结束并退出") }
        var cancelDownloadsButton: String { self == .closing ? L("取消下载并关闭") : L("取消下载并退出") }
    }
    /// Recheck after every prompt, including the modal retry loop when a note fails to save.
    static func decision(intent: Intent = .closing, approved: Set<Activity.ID>, pending: () -> [Activity], saveNotes: () -> Bool) -> Decision {
        func prompt() -> Decision? {
            let items = pending()
            guard items.contains(where: { !approved.contains($0.id) }) else { return nil }
            var jobs: [String] = [], downloads: [String] = []
            for item in items {
                switch item.id {
                case .terminal: jobs.append(item.title)
                case .download: downloads.append(item.title)
                }
            }
            guard let message = confirmation(busy: jobs, downloads: downloads, intent: intent) else { return nil }
            return .confirm(message, Set(items.map(\.id)))
        }
        if let request = prompt() { return request }
        guard saveNotes() else { return .cancel }
        return prompt() ?? .allow
    }

    static func message(busy titles: [String], intent: Intent = .closing) -> String? {
        switch titles.count {
        case 0: nil
        case 1: L("终端页签「%@」中有任务正在运行，%@结束它。", titles[0], intent.action)
        default: L("%@ 个终端页签中有任务正在运行（%@），%@结束它们。", "\(titles.count)", titles.joined(separator: L("、")), intent.action)
        }
    }
    static func message(downloads titles: [String], intent: Intent = .closing) -> String? {
        switch titles.count {
        case 0: nil
        case 1: L("「%@」尚未下载完成，%@取消下载。", titles[0], intent.action)
        default: L("%@ 个下载尚未完成（%@），%@取消它们。", "\(titles.count)", titles.joined(separator: L("、")), intent.action)
        }
    }
    /// One sheet for everything a close would end: running terminal jobs, unfinished browser downloads, or both.
    static func confirmation(busy: [String], downloads: [String], intent: Intent = .closing) -> Confirmation? {
        switch (message(busy: busy, intent: intent), message(downloads: downloads, intent: intent)) {
        case (nil, nil): nil
        case (let jobs?, nil): Confirmation(title: L("终端中有任务正在运行"), message: jobs, button: intent.endButton)
        case (nil, let files?): Confirmation(title: L("有下载尚未完成"), message: files, button: intent.cancelDownloadsButton)
        case (let jobs?, let files?): Confirmation(title: L("终端任务与下载尚未完成"), message: jobs + "\n" + files, button: intent.endButton)
        }
    }
}
