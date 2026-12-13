import AppKit
import Darwin
import QuartzCore
import SwiftUI

/// Lightweight process RAM/CPU/FPS monitor (pure Mach `task_info` + `proc_pidinfo` + `CADisplayLink`).
/// Sampling runs ONLY when an observer (the Performance HUD or Settings → Performance) is active,
/// adding 0.0% CPU overhead during normal use.
@MainActor
final class ResourceMonitor: ObservableObject {
    @Published private(set) var authMemoryMB: Double = 0
    @Published private(set) var agentMemoryMB: Double = 0
    @Published private(set) var cpuPercent: Double = 0
    @Published private(set) var fps: Double = 0
    @Published private(set) var workers: [AgentProvider: WorkerMetrics] = [:]

    struct WorkerMetrics: Equatable {
        let pid: Int32
        let memoryMB: Double
        let cpuPercent: Double?
    }

    private var previousWorkers: [AgentProvider: (pid: Int32, seconds: Double)] = [:]

    private weak var controller: WorkspaceController?
    private var timer: Timer?
    private var displayLink: CADisplayLink?
    private var activeConsumers = 0
    private var isOccluded = false
    private var frameCount = 0
    private var lastFrameTick = CACurrentMediaTime()
    private var lastCPUTime: Double = 0
    private var lastWallTime: CFAbsoluteTime = 0

    init(controller: WorkspaceController? = nil) {
        self.controller = controller
    }

    func beginObserving(hostWindow: NSWindow? = nil) {
        activeConsumers += 1
        guard activeConsumers == 1 else { return }
        sampleNow()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isOccluded else { return }
                self.sampleNow()
            }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        startFPS(on: hostWindow ?? NSApp.keyWindow ?? NSApp.windows.first)
        if isOccluded { displayLink?.isPaused = true }
    }

    func endObserving() {
        activeConsumers = max(0, activeConsumers - 1)
        guard activeConsumers == 0 else { return }
        forceStop()
    }

    func forceStop() {
        activeConsumers = 0
        timer?.invalidate()
        timer = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    func setOccluded(_ occluded: Bool) {
        isOccluded = occluded
        displayLink?.isPaused = occluded
        if !occluded && activeConsumers > 0 {
            lastFrameTick = CACurrentMediaTime()
            frameCount = 0
            sampleNow()
        }
    }

    private func startFPS(on window: NSWindow?) {
        guard let v = window?.contentView else { return }
        lastFrameTick = CACurrentMediaTime()
        frameCount = 0
        let dl = v.displayLink(target: self, selector: #selector(frameTick(_:)))
        if #available(macOS 14.0, *) {
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    @objc private func frameTick(_ sender: CADisplayLink) {
        frameCount += 1
        let now = CACurrentMediaTime()
        let dt = now - lastFrameTick
        if dt >= 0.5 {
            fps = Double(frameCount) / dt
            frameCount = 0
            lastFrameTick = now
        }
    }

    func sampleNow() {
        authMemoryMB = Self.currentProcessFootprintMB()
        let pids = controller?.agents.workerPids() ?? [:]
        var samples: [AgentProvider: WorkerMetrics] = [:]
        var next: [AgentProvider: (pid: Int32, seconds: Double)] = [:]
        let wall = ProcessInfo.processInfo.systemUptime
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let factor = Double(timebase.numer) / Double(max(1, timebase.denom)) / 1_000_000_000
        for (provider, pid) in pids {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let seconds = (Double(info.pti_total_user) + Double(info.pti_total_system)) * factor
            let elapsed = wall - lastWallTime
            var percent: Double?
            if let old = previousWorkers[provider], old.pid == pid, elapsed > 0, seconds >= old.seconds {
                percent = (seconds - old.seconds) * 100 / elapsed
            }
            next[provider] = (pid, seconds)
            samples[provider] = WorkerMetrics(pid: pid, memoryMB: Double(info.pti_resident_size) / (1024 * 1024), cpuPercent: percent)
        }
        previousWorkers = next
        workers = samples
        agentMemoryMB = samples.values.reduce(0) { $0 + $1.memoryMB }
        let cpu = Self.currentProcessCPUTimeSeconds()
        if lastWallTime > 0, wall > lastWallTime, cpu >= lastCPUTime {
            cpuPercent = ((cpu - lastCPUTime) / (wall - lastWallTime)) * 100.0
        }
        lastWallTime = wall
        lastCPUTime = cpu
    }

    // MARK: Mach / BSD low-level samplers

    nonisolated static func currentProcessFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            return Double(info.phys_footprint) / (1024 * 1024)
        }
        return Double(processResidentBytes(pid: getpid())) / (1024 * 1024)
    }

    nonisolated static func processResidentBytes(pid: pid_t) -> UInt64 {
        var ti = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, size) == size else { return 0 }
        return ti.pti_resident_size
    }

    nonisolated static func currentProcessCPUTimeSeconds() -> Double {
        var info = task_thread_times_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_thread_times_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
        let sys = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
        return user + sys
    }
}

/// Compact floating HUD (`⌘⇧I`) showing live FPS, RAM, ACP RAM, CPU %, and card count.
struct PerformanceHUDView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @ObservedObject var monitor: ResourceMonitor

    var body: some View {
        let cards = session.activeCanvas?.blocks.count ?? 0
        HStack(spacing: 10) {
            metric(label: "FPS", value: monitor.fps > 0 ? "\(Int(monitor.fps.rounded()))" : "—",
                   color: monitor.fps >= 90 ? Theme.success : (monitor.fps >= 55 ? Theme.textPrimary : Theme.warning))
            divider
            metric(label: "App", value: String(format: "%.0f MB", monitor.authMemoryMB), color: Theme.textPrimary)
            divider
            metric(label: "Agents", value: String(format: "%.0f MB", monitor.agentMemoryMB),
                   color: monitor.agentMemoryMB > 1 ? Theme.accent : Theme.textTertiary)
            divider
            metric(label: "CPU", value: String(format: "%.1f%%", monitor.cpuPercent), color: Theme.textPrimary)
            divider
            metric(label: "Cards", value: "\(cards)", color: Theme.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        .onAppear { monitor.beginObserving(hostWindow: session.window) }
        .onDisappear { monitor.endObserving() }
        .help("Performance HUD (⌘⇧I)")
    }

    private var divider: some View {
        Rectangle().fill(Theme.divider).frame(width: 1, height: 12)
    }

    private func metric(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Text(value)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
    }
}
