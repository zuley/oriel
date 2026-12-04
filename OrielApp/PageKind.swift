import Foundation

enum PageKind: CaseIterable, Hashable {
    case terminal, novel, stocks, notes, browser
    var title: String { switch self { case .terminal: L("终端"); case .novel: L("小说"); case .stocks: L("自选股"); case .notes: L("便签"); case .browser: L("浏览器") } }
    var symbolName: String? { switch self { case .terminal: "terminal"; case .novel: "book"; case .stocks: nil; case .notes: "note.text"; case .browser: "globe" } }
}
