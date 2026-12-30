import XCTest

/// R04: which closes need a confirmation, and what it says.
final class CloseGuardTests: XCTestCase {
    func testIdleCloseStillChecksNotes() {
        XCTAssertNil(CloseGuard.message(busy: []))
        XCTAssertEqual(CloseGuard.decision(approved: [], pending: { [] }, saveNotes: { true }), .allow)
        XCTAssertEqual(CloseGuard.decision(approved: [], pending: { [] }, saveNotes: { false }), .cancel)
    }

    func testApprovalCoversOnlyTheTasksShownEvenWhenNamesMatch() throws {
        let first = CloseGuard.Activity(id: .download(UUID()), title: "report.zip")
        let next = CloseGuard.Activity(id: .download(UUID()), title: first.title)
        let job = CloseGuard.Activity(id: .terminal(7), title: "build")
        let replacement = CloseGuard.Activity(id: .terminal(9), title: job.title)
        let approved: Set = [first.id, job.id]
        for intent in [CloseGuard.Intent.closing, .quitting] {
            let confirmation = try XCTUnwrap(CloseGuard.confirmation(busy: [job.title], downloads: [first.title], intent: intent))
            for pending in [[next, job], [first, replacement]] {
                let result = CloseGuard.decision(intent: intent, approved: approved, pending: { pending }, saveNotes: {
                    XCTFail("New work must be confirmed first")
                    return true
                })
                XCTAssertEqual(result, .confirm(confirmation, Set(pending.map(\.id))))
            }
            XCTAssertEqual(CloseGuard.decision(intent: intent, approved: approved, pending: { [first] }, saveNotes: { true }), .allow)
        }
    }

    func testNewDownloadDuringNoteSaveNeedsAnotherConfirmation() throws {
        let file = CloseGuard.Activity(id: .download(UUID()), title: "new.zip")
        var pending: [CloseGuard.Activity] = []
        let result = CloseGuard.decision(approved: [], pending: { pending }, saveNotes: { pending.append(file); return true })
        let prompt = try XCTUnwrap(CloseGuard.confirmation(busy: [], downloads: [file.title]))
        XCTAssertEqual(result, .confirm(prompt, [file.id]))
    }

    func testMessageNamesTheBusyTabs() throws {
        let one = try XCTUnwrap(CloseGuard.message(busy: ["oriel"]))
        XCTAssertTrue(one.contains("oriel"))
        let two = try XCTUnwrap(CloseGuard.message(busy: ["oriel", "~"]))
        XCTAssertTrue(two.contains("2"))
        XCTAssertTrue(two.contains("oriel") && two.contains("~"))
    }

    func testUnfinishedDownloadsNeedConfirmation() throws {
        XCTAssertNil(CloseGuard.message(downloads: []))
        let one = try XCTUnwrap(CloseGuard.message(downloads: ["report.zip"]))
        XCTAssertTrue(one.contains("report.zip"))
        let two = try XCTUnwrap(CloseGuard.message(downloads: ["a.zip", "b.dmg"]))
        XCTAssertTrue(two.contains("2") && two.contains("a.zip") && two.contains("b.dmg"))
        XCTAssertNotEqual(CloseGuard.message(downloads: ["a.zip"]), CloseGuard.message(downloads: ["a.zip"], intent: .quitting))
        XCTAssertTrue(try XCTUnwrap(CloseGuard.message(downloads: ["a.zip"], intent: .quitting)).contains("Oriel"))
    }

    func testConfirmationCombinesTerminalsAndDownloads() throws {
        XCTAssertNil(CloseGuard.confirmation(busy: [], downloads: []))
        let jobs = try XCTUnwrap(CloseGuard.confirmation(busy: ["oriel"], downloads: []))
        XCTAssertEqual(jobs, .init(title: L("终端中有任务正在运行"), message: CloseGuard.message(busy: ["oriel"])!, button: L("结束并关闭")))
        let files = try XCTUnwrap(CloseGuard.confirmation(busy: [], downloads: ["a.zip"]))
        XCTAssertEqual(files, .init(title: L("有下载尚未完成"), message: CloseGuard.message(downloads: ["a.zip"])!, button: L("取消下载并关闭")))
        XCTAssertEqual(CloseGuard.confirmation(busy: [], downloads: ["a.zip"], intent: .quitting)?.button, L("取消下载并退出"))
        let both = try XCTUnwrap(CloseGuard.confirmation(busy: ["oriel"], downloads: ["a.zip"]))
        XCTAssertTrue(both.message.contains("oriel") && both.message.contains("a.zip"))
        XCTAssertEqual(both.button, L("结束并关闭"))
        XCTAssertNotEqual(both.title, jobs.title)
    }

    func testQuittingUsesADifferentActionFromClosing() throws {
        let closing = try XCTUnwrap(CloseGuard.message(busy: ["oriel"]))
        let quitting = try XCTUnwrap(CloseGuard.message(busy: ["oriel"], intent: .quitting))
        XCTAssertNotEqual(closing, quitting)
        XCTAssertTrue(quitting.contains("Oriel"))
    }
}
