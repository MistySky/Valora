import AppKit
import Observation
import SwiftUI

/// Observable visibility state shared by the two status-item routes. The
/// controller updates these values immediately when Settings changes, so an
/// already-open panel drops/adds its section without keeping hidden providers
/// alive.
@MainActor
final class MenuBarPanelVisibility: ObservableObject {
    @Published private var monitor = true
    @Published private var calendar = true

    // Reapplying preferences can repair the status items without invalidating
    // the open popover when both sections are already in the requested state.
    var monitorVisible: Bool {
        get { monitor }
        set { if monitor != newValue { monitor = newValue } }
    }

    var calendarVisible: Bool {
        get { calendar }
        set { if calendar != newValue { calendar = newValue } }
    }
}

/// One Calmon-material panel: a compact three-column monitor card followed by the
/// existing calendar content. The outer ScrollView is the only scroll view;
/// CalmonCalendarView is embedded with its own scroll disabled.
struct CalendarMonitorSharedView: View {
    let monitor: SystemMonitor
    let calendar: CalmonCalendarModel
    @ObservedObject var visibility: MenuBarPanelVisibility
    let maxHeight: CGFloat
    var onClose: () -> Void

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                if visibility.monitorVisible {
                    MonitorSummarySection(monitor: monitor)
                }
                if visibility.calendarVisible {
                    CalmonCalendarView(
                        model: calendar,
                        maxHeight: maxHeight,
                        onClose: onClose,
                        embedsScroll: false)
                }
            }
            .frame(width: UIStyle.Metrics.menuBarPopoverWidth)
        }
        .frame(width: UIStyle.Metrics.menuBarPopoverWidth)
        .frame(maxHeight: maxHeight)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.escape) { onClose(); return .handled }
    }
}

/// Keep snapshot observation local to the visible monitor section. The
/// calendar, focus and scroll container have no dependency on sampling.
struct MonitorSummarySection: View {
    let monitor: SystemMonitor

    var body: some View {
        MonitorSummaryCard(snapshot: monitor.snapshot).equatable()
    }
}

/// The visible and spoken labels share one formatted value per field. Changes
/// below display precision and unrelated CPU samples keep the same grid.
struct MonitorSummaryCard: View, Equatable {
    private let memoryTotal: String
    private let memoryRemaining: String
    private let diskTotal: String
    private let diskRemaining: String
    private let uptime: String

    init(snapshot: SystemMonitor.Snapshot) {
        memoryTotal = snapshot.memory.map { UIStyle.memoryCapacityString($0.total) } ?? "--"
        memoryRemaining = snapshot.memory?.unusedCapacity.map(UIStyle.memoryRemainingString) ?? "--"
        diskTotal = snapshot.disk.map { UIStyle.diskCapacityString($0.total) } ?? "--"
        diskRemaining = snapshot.disk.map { UIStyle.diskCapacityString($0.available) } ?? "--"
        uptime = MonitorSummaryFormat.uptime(snapshot.uptime)
    }

    var accessibilityText: String {
        "内存 \(memoryTotal)，剩余 \(memoryRemaining)，磁盘 \(diskTotal)，剩余 \(diskRemaining)，\(uptime)"
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12) {
            GridRow {
                Text("内存 \(memoryTotal) \(memoryRemaining)")
                Text("磁盘 \(diskTotal) \(diskRemaining)")
                Text(uptime)
            }
        }
        .font(UIStyle.Fonts.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(UIStyle.Metrics.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: UIStyle.Metrics.cardCorner, style: .continuous)
                .fill(UIStyle.Colors.cardBackground)
        )
        .padding(UIStyle.Metrics.contentMargin)
        .frame(width: UIStyle.Metrics.menuBarPopoverWidth)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }
}

/// Pure formatting decisions for the three-row summary. Missing values always
/// render as `--`; no zero or sample-language value is synthesized.
enum MonitorSummaryFormat {
    static func total(_ value: String?) -> String {
        "总计 \(value ?? "--")"
    }
    static func remaining(_ value: String?) -> String {
        "剩余 \(value ?? "--")"
    }
    static func uptime(_ value: String) -> String {
        value.isEmpty ? "--" : value
    }
}
