import AppKit
import Darwin
import SwiftTerm

@MainActor
public final class ShellTerminalView: LocalProcessTerminalView {
    public var onExit: (() -> Void)?, onTitleChange: (() -> Void)?
    public private(set) var isRunning = false
    public private(set) var workingDirectoryName: String?
    private var isClosing = false, closingForeground: pid_t = -1
    private static var pendingShutdowns: [ObjectIdentifier: ShellTerminalView] = [:]
    private let directoryObserver = DirectoryObserver()
    public override var needsPanelToBecomeKey: Bool { true }
    public override init(frame: NSRect) { super.init(frame: frame); installObserver() }
    public required init?(coder: NSCoder) { super.init(coder: coder); installObserver() }

    private func installObserver() {
        directoryObserver.onDirectory = { [weak self] dir in
            let name = Self.directoryName(from: dir); guard let self, name != self.workingDirectoryName else { return }
            self.workingDirectoryName = name; self.onTitleChange?()
        }
        processDelegate = directoryObserver
    }
    public var shellPID: pid_t { isRunning ? process.shellPid : 0 }
    public var foregroundJobGroup: pid_t? {
        guard isRunning, !isClosing, process.shellPid > 0 else { return nil }
        let group = tcgetpgrp(process.childfd)
        return group > 0 && group != process.shellPid ? group : nil
    }
    public var hasForegroundJob: Bool { foregroundJobGroup != nil }

    static func directoryName(from reported: String?) -> String? {
        guard var path = reported, !path.isEmpty else { return nil }
        if path.hasPrefix("file://") { path = String(path.dropFirst(7)); if let slash = path.firstIndex(of: "/") { path = String(path[slash...]) }; path = path.removingPercentEncoding ?? path }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == "/" { return "/" }; if path == FileManager.default.homeDirectoryForCurrentUser.path { return "~" }
        let name = (path as NSString).lastPathComponent; return name.isEmpty ? nil : name
    }

    public func launchShell() -> Bool {
        let acct = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) }
        guard let shell = [acct, "/bin/zsh"].compactMap({ $0 }).first(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        font = .monospacedSystemFont(ofSize: 12, weight: .regular); nativeForegroundColor = NSColor(white: 0.9, alpha: 1); nativeBackgroundColor = .black; setAccessibilityLabel("终端")
        var env = ProcessInfo.processInfo.environment; env["TERM"] = "xterm-256color"; env["TERM_PROGRAM"] = "Oriel"; env["SHELL"] = shell; env["HOME"] = home
        if URL(fileURLWithPath: shell).lastPathComponent == "zsh", let startup = Bundle.main.url(forResource: "OrielZsh", withExtension: nil) {
            env["ORIEL_ORIGINAL_ZDOTDIR"] = env["ZDOTDIR"]; env["ZDOTDIR"] = startup.path
        }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        startProcess(executable: shell, args: ["-i"], environment: env.map { "\($0.key)=\($0.value)" }, execName: "-" + URL(fileURLWithPath: shell).lastPathComponent, currentDirectory: home)
        isRunning = process.running; return isRunning
    }

    public func endSession() {
        onExit = nil; guard isRunning, !isClosing, process.shellPid > 0 else { return }; isClosing = true; closingForeground = tcgetpgrp(process.childfd)
        signalForeground(SIGHUP); kill(process.shellPid, SIGHUP); terminate(); Self.pendingShutdowns[ObjectIdentifier(self)] = self
        Task { @MainActor [self] in try? await Task.sleep(for: .milliseconds(500)); finishShutdown(); while isRunning { try? await Task.sleep(for: .milliseconds(100)) } }
    }
    public static func finishPendingShutdowns() { Array(pendingShutdowns.values).forEach { $0.finishShutdown() } }
    private func finishShutdown() { guard Self.pendingShutdowns.removeValue(forKey: ObjectIdentifier(self)) != nil else { return }; signalForeground(SIGKILL); if isRunning { kill(process.shellPid, SIGKILL) } }

    private func signalForeground(_ signal: Int32) {
        let group = closingForeground; guard group > 0 else { return }; let byteCount = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), nil, 0); guard byteCount > 0 else { return }
        var members = [pid_t](repeating: 0, count: Int(byteCount) / MemoryLayout<pid_t>.stride)
        let read = members.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), $0.baseAddress, Int32($0.count)) }
        let count = max(0, Int(read) / MemoryLayout<pid_t>.stride)
        if members.prefix(count).contains(where: { $0 > 0 && getsid($0) == process.shellPid && getpgid($0) == group }) { killpg(group, signal) }
    }
    public override func processTerminated(_ source: LocalProcess, exitCode: Int32?) { isRunning = false; super.processTerminated(source, exitCode: exitCode); onExit?() }
}

@MainActor
private final class DirectoryObserver: @preconcurrency LocalProcessTerminalViewDelegate {
    var onDirectory: (@MainActor (String?) -> Void)?
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { onDirectory?(directory) }
}
