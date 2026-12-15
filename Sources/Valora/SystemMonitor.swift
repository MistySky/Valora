// Migrated from MistySky/Calmon commit 72235116e1420fa081e8f694991a32809f81498d,
// CalMon/Monitoring/SystemMonitor.swift. Public API calculations and lifecycle
// are retained; an injected QA snapshot and explicit sleep handling are added.
import AppKit
import Darwin
import Foundation
import Observation
import os

/// Owns the single 3 s monitoring schedule, the raw Mach/libproc reads and the
/// current whole-machine snapshot. Menu bar, rings, capacity text and the
/// composition bar all read the same snapshot published here.
@MainActor
@Observable
final class SystemMonitor {

    // MARK: - Snapshot types

    struct CPUSnapshot {
        /// Whole-machine CPU usage, 0–100, normalised across all cores.
        /// `nil` means "no valid sample yet" (first sample / after wake).
        var usage: Double?
        /// Same-interval user / system split, 0–100, from the same ticks.
        var userUsage: Double?
        var systemUsage: Double?
    }

    /// Whole-machine memory in raw bytes. `used` matches Activity Monitor's
    /// "Memory Used" (see docs/validation/METRICS.md for the verified mapping).
    struct MemorySnapshot {
        var total: UInt64
        var used: UInt64

        var usedPercent: Double? { total > 0 ? Double(used) / Double(total) * 100 : nil }
        /// Remaining capacity from the same snapshot (never negative).
        var unusedCapacity: UInt64? { total > used ? total - used : nil }
    }

    struct DiskSnapshot {
        var volumePath: String
        var volumeIdentifier: String?
        var total: UInt64
        var available: UInt64
        var used: UInt64
        var usedPercent: Double? { total > 0 ? Double(used) / Double(total) * 100 : nil }
        /// Remaining capacity from the same snapshot (never negative).
        var unusedCapacity: UInt64? { total > used ? total - used : nil }
    }

    struct DeviceSnapshot {
        var chip: String
        var osVersion: String
    }

    struct Snapshot {
        var cpu = CPUSnapshot()
        var memory: MemorySnapshot?
        var disk: DiskSnapshot?
        var device = DeviceSnapshot(chip: "未知", osVersion: "未知")
        var uptime = ""
        var timestamp = Date.distantPast
    }

    /// Only the two displayed percentages can change the status item.
    struct MenuBarReading: Equatable {
        let cpu: Int?
        let memory: Int?

        static func from(_ snapshot: Snapshot) -> Self {
            func rounded(_ percent: Double?) -> Int? {
                guard let percent, percent.isFinite else { return nil }
                return Int(exactly: percent.rounded())
            }
            return Self(cpu: rounded(snapshot.cpu.usage), memory: rounded(snapshot.memory?.usedPercent))
        }
    }

    enum ApplicationState: Equatable {
        case idle
        case loading
        case ready
        case unavailable(String)
    }

    // MARK: - Published state

    private(set) var menuBarReading = MenuBarReading(cpu: nil, memory: nil)
    private(set) var snapshot = Snapshot() {
        didSet {
            // Include CPU baseline resets and injected samples. The open panel
            // continues to observe every full-precision snapshot.
            let reading = MenuBarReading.from(snapshot)
            if reading != menuBarReading { menuBarReading = reading }
        }
    }
    private(set) var applications: [AppMemoryReader.AppUsage] = []
    private(set) var applicationState: ApplicationState = .idle
    /// Set only by injected QA/preview; production remains false.
    private(set) var previewInjected = false
    /// True only for historical QA/audit monitors that inject a fake reader.
    /// Production construction has no reader and cannot enumerate processes.
    var hasInjectedApplicationReader: Bool { reader != nil }

    // MARK: - Control

    private(set) var isRunning = false
    private var panelVisible = false
    @ObservationIgnored private var samplingSession: SamplingSession?
    private(set) var isSampling = false
    private(set) var sampleStartCount = 0
    private(set) var sampleCompletionCount = 0
    private(set) var staleSampleDiscardCount = 0
    private var pendingImmediate = false
    private var nextDiskRead = DispatchTime.now()
    private var previousTicks: CPUTicks?
    private var previousTicksAt: DispatchTime?
    /// Bumped whenever the sampling lifecycle changes so results from a stale
    /// in-flight sample can be discarded instead of written back.
    private var generation = 0

    /// Optional injected reader is used only by historical QA/audit code. The
    /// production app constructs SystemMonitor without a reader, so opening a
    /// panel never enumerates running applications or reads process memory.
    private let reader: (any AppMemoryReading)?
    private let sampleQueue: DispatchQueue

    init(reader: (any AppMemoryReading)? = nil,
         sampleQueue: DispatchQueue = DispatchQueue(label: "com.calmon.monitoring.sample", qos: .utility)) {
        self.reader = reader
        self.sampleQueue = sampleQueue
    }

    // MARK: - Lifecycle

    /// The timer and queued system reads share one lifetime. Changes to the
    /// panel or CPU baseline invalidate samples without retiring this timer.
    @MainActor
    final class SamplingSession {
        let allowsSampling: OSAllocatedUnfairLock<Bool>
        let timer: Timer

        init(tick: @escaping @MainActor @Sendable () -> Void) {
            let gate = OSAllocatedUnfairLock(initialState: true)
            allowsSampling = gate
            timer = Timer(timeInterval: 3, repeats: true) { _ in
                Task { @MainActor in
                    guard gate.withLock({ $0 }) else { return }
                    tick()
                }
            }
            timer.tolerance = 0.3
        }

        isolated deinit {
            allowsSampling.withLock { $0 = false }
            timer.invalidate()
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation &+= 1
        previousTicks = nil
        previousTicksAt = nil
        snapshot.cpu.usage = nil
        let session = SamplingSession { [weak self] in self?.tick() }
        samplingSession = session
        RunLoop.main.add(session.timer, forMode: .common)
        tick(force: isSampling)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        samplingSession = nil
        generation &+= 1
        pendingImmediate = false
        previousTicks = nil
        previousTicksAt = nil
        snapshot.cpu.usage = nil
        snapshot.disk = nil
        applications = []
        applicationState = .idle
        panelVisible = false
        reader?.purge()
    }

    isolated deinit { stop() }

    /// Called by the menu bar controller when the monitoring popover opens/closes.
    func setPanelVisible(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        generation &+= 1
        if visible {
            nextDiskRead = .now()
            applicationState = applications.isEmpty ? .loading : .ready
            tick(force: true)
        } else {
            applications = []
            applicationState = .idle
            reader?.trimCache()
        }
    }

    /// Sleep/wake: rebuild the CPU baseline so the next sample is a fresh interval.
    func handleWake() {
        generation &+= 1
        previousTicks = nil
        previousTicksAt = nil
        snapshot.cpu.usage = nil
        nextDiskRead = .now()
        if isRunning { tick(force: true) }
    }

    // MARK: - Scheduling

    private func tick(force: Bool = false) {
        guard isRunning, let mayRead = samplingSession?.allowsSampling else { return }
        if isSampling {
            // A forced tick (panel opened) is queued so the panel still samples
            // immediately once the in-flight sample finishes.
            if force { pendingImmediate = true }
            return
        }
        isSampling = true
        sampleStartCount &+= 1

        // Only an explicitly injected QA reader can request application rows.
        // Production has no reader and therefore never touches NSWorkspace or
        // libproc for application memory.
        let wantApps = panelVisible && reader != nil
        let now = DispatchTime.now()
        let doDisk = panelVisible && (force || now >= nextDiskRead)
        if doDisk { nextDiskRead = now + 30_000_000_000 }

        let priorTicks = previousTicks
        let priorTicksAt = previousTicksAt
        // The injected reader synchronizes its cache with purge/trim. Transfer
        // only that reader, never the whole monitor, for a blocking sample.
        let sampleReader = wantApps ? reader : nil
        let runningApps = sampleReader?.runningApplications() ?? []
        let taskGeneration = generation

        sampleQueue.async { [weak self] in
            guard self != nil else { return }
            guard mayRead.withLock({ $0 }) else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.staleSampleDiscardCount &+= 1
                    self.completeSampling()
                }
                return
            }
            let sampleTime = DispatchTime.now()
            let ticks = Self.readCPUTicks()
            let vm = Self.readVMStatistics()
            var disk: DiskSnapshot?
            if doDisk { disk = Self.readDisk() }
            var apps: [AppMemoryReader.AppUsage] = []
            var appState: ApplicationState = .idle
            if let reader = sampleReader {
                let result = reader.sample(applications: runningApps)
                apps = result.rows
                appState = result.state
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    sampleReader?.trimCache()
                    return
                }
                let stale = !self.isRunning || taskGeneration != self.generation
                if stale {
                    self.staleSampleDiscardCount &+= 1
                    // Discard the result (and any icon cache the stale sample
                    // refilled) so a closed panel cannot be repopulated.
                    if wantApps { self.reader?.trimCache() }
                } else {
                    self.sampleCompletionCount &+= 1
                    self.apply(ticks: ticks, prior: priorTicks, priorAt: priorTicksAt, sampleTime: sampleTime, vm: vm, disk: disk, diskAttempted: doDisk, apps: apps, appState: appState, wantApps: wantApps)
                }
                self.completeSampling()
            }
        }
    }

    private func completeSampling() {
        isSampling = false
        if pendingImmediate, isRunning {
            pendingImmediate = false
            tick()
        }
    }

    private func apply(ticks: CPUTicks?, prior: CPUTicks?, priorAt: DispatchTime?, sampleTime: DispatchTime, vm: VMRaw?, disk: DiskSnapshot?, diskAttempted: Bool, apps: [AppMemoryReader.AppUsage], appState: ApplicationState, wantApps: Bool) {
        var newSnapshot = snapshot

        if let ticks {
            // A nil usage (zero delta / counter reset / implausible interval)
            // clears the old value so it is not shown as fresh; the next valid
            // interval restores it.
            let elapsed = priorAt.map { Double(sampleTime.uptimeNanoseconds &- $0.uptimeNanoseconds) / 1_000_000_000 }
            let breakdown = Self.cpuBreakdown(current: ticks, previous: prior, elapsed: elapsed, coreCount: ProcessInfo.processInfo.processorCount)
            newSnapshot.cpu.usage = breakdown.map { $0.user + $0.system }
            newSnapshot.cpu.userUsage = breakdown?.user
            newSnapshot.cpu.systemUsage = breakdown?.system
            previousTicks = ticks
            previousTicksAt = sampleTime
        } else {
            previousTicks = nil
            previousTicksAt = nil
            newSnapshot.cpu.usage = nil
            newSnapshot.cpu.userUsage = nil
            newSnapshot.cpu.systemUsage = nil
        }

        if let vm, let memory = Self.memorySnapshot(vm: vm) {
            newSnapshot.memory = memory
        } else {
            newSnapshot.memory = nil
        }

        // Distinguish "not scheduled this tick" from "asked and failed": only an
        // attempted read may clear the previous disk value to `--`.
        if diskAttempted {
            newSnapshot.disk = disk
        }
        if newSnapshot.device.chip == "未知" {
            newSnapshot.device = Self.deviceSnapshot()
        }
        newSnapshot.uptime = Self.uptimeString()
        newSnapshot.timestamp = Date()
        snapshot = newSnapshot

        if wantApps {
            applications = apps
            applicationState = appState
        }
    }

    /// QA-only snapshot injection. It does not start the timer or read any
    /// system/process data; the native status item/popover then render the same
    /// production view paths with an explicitly labelled sample.
    func verificationApply(snapshot: Snapshot,
                           applications: [AppMemoryReader.AppUsage] = [],
                           applicationState: ApplicationState = .ready) {
        self.snapshot = snapshot
        self.applications = applications
        self.applicationState = applicationState
        self.previewInjected = true
    }

    // MARK: - CPU

    struct CPUTicks: Equatable {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
    }

    nonisolated static func readCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    /// Verified in docs/validation/METRICS.md: handles counter width (32-bit
    /// Mach ticks), zero deltas and unreadable counters without fabricating 0%.
    struct CPUBreakdown {
        var user: Double
        var system: Double
        var idle: Double
    }

    /// Same-interval user / system / idle split, 0–100, normalised across cores.
    ///
    /// Mach CPU ticks advance ~106/s per core (measured 3181 ticks over 3 s on 10
    /// cores), so the total interval delta is bounded by coreCount × rate × elapsed.
    /// Any delta above that bound (or, when the interval is unknown, above 2^31)
    /// is treated as an unexplained counter reset and rejected, so a reset cannot
    /// be rendered as a plausible percentage. A genuine 32-bit wrap leaves a small
    /// delta and stays within the bound.
    nonisolated static func cpuBreakdown(current: CPUTicks, previous: CPUTicks?, elapsed: TimeInterval? = nil, coreCount: Int = 0) -> CPUBreakdown? {
        guard let previous else { return nil }
        let mask = UInt64(UInt32.max)
        let bound: UInt64 = {
            if let elapsed, elapsed > 0, coreCount > 0 {
                let maxTicksPerCorePerSecond = 200.0 // ~2× the measured ~106
                let value = Double(coreCount) * maxTicksPerCorePerSecond * (elapsed + 0.5)
                return value < Double(UInt64.max) ? UInt64(value) : UInt64.max
            }
            return 1 << 31
        }()
        func delta(_ now: UInt64, _ prev: UInt64) -> UInt64? {
            let n = now & mask
            let p = prev & mask
            if n >= p {
                let d = n - p
                return d <= bound ? d : nil
            }
            let wrapped = (mask - p) + n + 1
            return wrapped <= bound ? wrapped : nil
        }
        guard let dUser = delta(current.user, previous.user),
              let dSystem = delta(current.system, previous.system),
              let dIdle = delta(current.idle, previous.idle),
              let dNice = delta(current.nice, previous.nice) else { return nil }
        let total = dUser + dSystem + dIdle + dNice
        guard total > 0 else { return nil }
        let denominator = Double(total)
        return CPUBreakdown(
            user: Double(dUser) / denominator * 100,
            system: Double(dSystem + dNice) / denominator * 100,
            idle: Double(min(dIdle, total)) / denominator * 100
        )
    }

    nonisolated static func cpuUsage(current: CPUTicks, previous: CPUTicks?, elapsed: TimeInterval? = nil, coreCount: Int = 0) -> Double? {
        guard let breakdown = cpuBreakdown(current: current, previous: previous, elapsed: elapsed, coreCount: coreCount) else { return nil }
        return breakdown.user + breakdown.system
    }

    // MARK: - Memory

    struct VMRaw {
        var pageSize: UInt64
        var physical: UInt64
        var free: UInt64
        var wired: UInt64
        var purgeable: UInt64
        var speculative: UInt64
        var compressor: UInt64
        var external: UInt64
        var internalPages: UInt64
    }

    nonisolated static func readVMStatistics() -> VMRaw? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var physical: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &physical, &size, nil, 0) == 0, physical > 0 else { return nil }
        let p = UInt64(pageSize)
        func bytes(_ n: natural_t) -> UInt64 { UInt64(n) * p }
        return VMRaw(
            pageSize: p,
            physical: physical,
            free: bytes(stats.free_count),
            wired: bytes(stats.wire_count),
            purgeable: bytes(stats.purgeable_count),
            speculative: bytes(stats.speculative_count),
            compressor: bytes(stats.compressor_page_count),
            external: bytes(stats.external_page_count),
            internalPages: bytes(stats.internal_page_count)
        )
    }

    /// Memory Used = physical − (free − speculative) − file-backed pages.
    ///
    /// Verified against Activity Monitor on macOS 27 with a synchronized
    /// `vm_statistics64` dump (docs/validation/METRICS.md): speculative pages are
    /// treated as used, so the effective free term is `free_count − speculative_count`.
    ///
    /// Contradictory samples (a component larger than physical, or component sum
    /// exceeding physical) are rejected as invalid instead of being clamped into
    /// an impossible composition bar.
    nonisolated static func memorySnapshot(vm: VMRaw) -> MemorySnapshot? {
        guard vm.physical > 0,
              vm.free <= vm.physical,
              vm.speculative <= vm.free,
              vm.internalPages <= vm.physical,
              vm.purgeable <= vm.internalPages else { return nil }

        let app = vm.internalPages - vm.purgeable
        let wired = vm.wired
        let compressed = vm.compressor
        guard app <= vm.physical, wired <= vm.physical, compressed <= vm.physical else { return nil }
        // Subtract before adding to validate bounds without integer overflow.
        guard wired <= vm.physical - app,
              compressed <= vm.physical - app - wired else { return nil }
        let componentSum = app + wired + compressed

        let effectiveFree = vm.free - vm.speculative
        guard vm.external <= vm.physical - effectiveFree else { return nil }
        let used = vm.physical - effectiveFree - vm.external
        // Component bounds are still validated (invalid samples return nil); the
        // measurement itself is never adjusted to make a composition add up.
        guard componentSum <= used else { return nil }
        return MemorySnapshot(total: vm.physical, used: used)
    }

    // MARK: - Disk

    nonisolated static func readDisk() -> DiskSnapshot? {
        let url = FileManager.default.homeDirectoryForCurrentUser
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeURLKey,
            .volumeIdentifierKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0,
              let available = values.volumeAvailableCapacity,
              available >= 0, available <= total
        else { return nil }
        let volumeURL = values.volume ?? url
        return DiskSnapshot(
            volumePath: volumeURL.path,
            volumeIdentifier: values.volumeIdentifier.map { String(describing: $0) },
            total: UInt64(total),
            available: UInt64(available),
            used: UInt64(total - available)
        )
    }

    // MARK: - Device

    nonisolated static func deviceSnapshot() -> DeviceSnapshot {
        DeviceSnapshot(chip: chipName(), osVersion: osVersionString())
    }

    /// Time since boot, e.g. "已启动 3 天 4 小时". Public API, no shell.
    nonisolated static func uptimeString() -> String {
        let seconds = Int(ProcessInfo.processInfo.systemUptime)
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "已运行 \(days) 天" }
        if hours > 0 { return "已运行 \(hours) 小时" }
        return "已运行 \(minutes) 分"
    }

    nonisolated static func chipName() -> String {
        if let brand = sysctlString("machdep.cpu.brand_string"), !brand.isEmpty {
            return brand
        }
        if let model = sysctlString("hw.model"), !model.isEmpty {
            return model
        }
        return "未知"
    }

    nonisolated static func osVersionString() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion)"
    }

    nonisolated static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
