import Combine
import Darwin
import Foundation

struct WindowResourceUsage: Equatable, Sendable {
    var memory: UInt64 = 0, cpu: Double = 0, terminalBytes: UInt64 = 0, webBytes: UInt64 = 0, textBytes: UInt64 = 0
    var isEmpty: Bool { memory == 0 && cpu < 0.05 }
    var memoryText: String { ResourceFormat.memory(memory) }
    var cpuText: String { ResourceFormat.cpu(cpu) }
    var helpText: String {
        guard !isEmpty else { return L("没有可单独统计的终端或网页进程；主进程的共用开销不计入单窗。") }
        var parts: [String] = []
        if terminalBytes > 0 { parts.append(L("终端 %@", ResourceFormat.memory(terminalBytes))) }
        if webBytes > 0 { parts.append(L("网页 %@", ResourceFormat.memory(webBytes))) }
        if textBytes > 0 { parts.append(L("正文约 %@", ResourceFormat.memory(textBytes))) }
        return parts.joined(separator: " · ") + L("\n含后台页签；CPU 按单核 100% 计，只统计终端与网页进程。")
    }
}

struct WindowResourceSources: Equatable, Sendable { var terminalPIDs: [pid_t] = [], webPIDs: [pid_t] = [], textBytes: UInt64 = 0 }

enum ResourceFormat {
    static func memory(_ b: UInt64) -> String {
        b >= 1 << 30 ? String(format: "%.1f GB", Double(b) / Double(1 << 30)) : (b >= 1 << 20 ? String(format: "%.1f MB", Double(b) / Double(1 << 20)) : (b >= 1 << 10 ? String(format: "%.0f KB", Double(b) / Double(1 << 10)) : "\(b) B"))
    }
    static func cpu(_ p: Double) -> String { p >= 99.95 ? String(format: "%.0f%%", p) : String(format: "%.1f%%", p) }
}

enum ProcessUsageReader {
    static func usage(of pid: pid_t) -> (cpu: UInt64, memory: UInt64, start: UInt64)? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
        return rc == 0 ? (info.ri_user_time + info.ri_system_time, info.ri_phys_footprint, info.ri_proc_start_abstime) : nil
    }
    static func descendants(of pid: pid_t) -> [pid_t] {
        var out: [pid_t] = [], queue = [pid], i = 0
        while i < queue.count && out.count < 256 {
            let parent = queue[i]; i += 1; var buf = [pid_t](repeating: 0, count: 128)
            let count = buf.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
            for child in buf.prefix(max(0, Int(count))) where child > 0 && child != parent && !out.contains(child) { out.append(child); queue.append(child) }
        }
        return out
    }
}

@MainActor
final class ResourceSampler: ObservableObject {
    static let shared = ResourceSampler(), interval: TimeInterval = 2
    @Published private(set) var windows: [UUID: WindowResourceUsage] = [:]
    private var timer: Timer?, provider: (() -> [(id: UUID, sources: WindowResourceSources)])?
    var isRunning: Bool { timer != nil }
    private var lastCPU: [pid_t: (ticks: UInt64, start: UInt64, at: UInt64)] = [:]
    func start(windows: @escaping () -> [(id: UUID, sources: WindowResourceSources)]) {
        provider = windows; guard timer == nil else { return }; sample()
        timer = Timer.common(interval: Self.interval, repeats: true) { [weak self] in self?.sample() }
    }
    func stop() { timer?.invalidate(); timer = nil; provider = nil; lastCPU = [:]; windows = [:] }
    func sample() {
        guard let provider else { return }; let now = mach_absolute_time()
        var live: Set<pid_t> = [], readings: [pid_t: (memory: UInt64, cpu: Double)] = [:], result: [UUID: WindowResourceUsage] = [:]
        func read(_ pid: pid_t) -> (memory: UInt64, cpu: Double)? {
            if let cached = readings[pid] { return cached }; guard pid > 0, let s = ProcessUsageReader.usage(of: pid) else { return nil }
            let val = (s.memory, percent(pid, s.cpu, s.start, now)); readings[pid] = val; live.insert(pid); return val
        }
        for w in provider() {
            var u = WindowResourceUsage(), seen: Set<pid_t> = []
            func add(_ pid: pid_t, terminal: Bool) {
                guard pid > 0, seen.insert(pid).inserted, let v = read(pid) else { return }
                u.memory += v.memory; u.cpu += v.cpu; if terminal { u.terminalBytes += v.memory } else { u.webBytes += v.memory }
            }
            for shell in w.sources.terminalPIDs { add(shell, terminal: true); ProcessUsageReader.descendants(of: shell).forEach { add($0, terminal: true) } }
            w.sources.webPIDs.forEach { add($0, terminal: false) }; u.textBytes = w.sources.textBytes; u.memory += w.sources.textBytes; result[w.id] = u
        }
        lastCPU = lastCPU.filter { live.contains($0.key) }; if result != windows { windows = result }
    }
    private func percent(_ pid: pid_t, _ ticks: UInt64, _ start: UInt64, _ now: UInt64) -> Double {
        defer { lastCPU[pid] = (ticks, start, now) }
        guard let last = lastCPU[pid], last.start == start, now > last.at, ticks >= last.ticks else { return 0 }
        return Double(ticks - last.ticks) / Double(now - last.at) * 100
    }
}
