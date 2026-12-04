import Foundation

enum CloseGuard {
    struct Terminal: Equatable { let title: String, busy: Bool }
    enum Intent {
        case closing, quitting
        var action: String { self == .closing ? L("关闭会") : L("退出 Oriel 会") }
    }
    static func busyTitles(_ terminals: [Terminal]) -> [String] { terminals.filter(\.busy).map(\.title) }
    static func message(busy titles: [String], intent: Intent = .closing) -> String? {
        switch titles.count {
        case 0: nil
        case 1: L("终端页签「%@」中有任务正在运行，%@结束它。", titles[0], intent.action)
        default: L("%@ 个终端页签中有任务正在运行（%@），%@结束它们。", "\(titles.count)", titles.joined(separator: L("、")), intent.action)
        }
    }
}
