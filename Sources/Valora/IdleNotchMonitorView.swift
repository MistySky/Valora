import SwiftUI

extension CodexUsageSnapshot {
    var hasMonitorDetail: Bool {
        fiveHour?.remainingPercent != nil || fiveHour?.resetsAt != nil
            || week?.remainingPercent != nil || week?.resetsAt != nil
            || resetAvailableCount != nil || resetCredits.contains { $0.expiresAt != nil }
    }

    func nextCreditExpiration(after now: Date) -> Date? {
        guard resetAvailableCount != 0 else { return nil }
        return resetCredits.compactMap(\.expiresAt).filter { $0 > now }.min()
    }
}

/// Each section owns a fixed slot inside the player's outer canvas.
struct IdleNotchMonitorView: View {
    let quota: CodexUsageSnapshot?
    let device: AudioDevice?
    var topSafeInset: CGFloat = 0

    private var visibleQuota: CodexUsageSnapshot? {
        quota?.hasMonitorDetail == true ? quota : nil
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let device { NotchHeadphoneReadings(device: device) }
                }
                .frame(height: 30)
                .overlay(alignment: .bottom) {
                    if device != nil, visibleQuota != nil {
                        Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5)
                            .accessibilityHidden(true)
                    }
                }
                if let snapshot = visibleQuota {
                    quotaDetails(snapshot)
                }
            }
            .padding(.top, topSafeInset)
            .frame(width: min(252, max(0, geometry.size.width - 42)))
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .monospacedDigit()
        .foregroundStyle(.white)
        .lineLimit(1)
    }

    private static let fiveHourColor = Color(red: 1, green: 0.706, blue: 0.286)
    private static let weeklyColor = Color(red: 0.345, green: 0.839, blue: 0.541)

    private func quotaDetails(_ snapshot: CodexUsageSnapshot) -> some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: 0) {
            // Keep the title close to the divider as the player gains a lyrics row.
            Spacer(minLength: 4).frame(maxHeight: 14)
            HStack {
                Text("Codex").font(.system(size: 13, weight: .semibold))
                Spacer()
                HStack(spacing: 10) {
                    legend("每周", color: Self.weeklyColor)
                    legend("5 小时", color: Self.fiveHourColor)
                }.accessibilityHidden(true)
            }
            Spacer(minLength: 3)
            quotaRow("5 小时", window: snapshot.fiveHour, color: Self.fiveHourColor)
            Spacer(minLength: 4)
            quotaRow("每周", window: snapshot.week, color: Self.weeklyColor)
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: CodexUsageSummaryFormatter.resetCredits(snapshot))
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 0)
                if let expiry = snapshot.nextCreditExpiration(after: now) {
                    Text(verbatim: "最近到期 " + CodexUsageSummaryFormatter.time(expiry))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.68))
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 10)
        }
        .padding(.bottom, 2)
    }

    private func legend(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.72))
        }
    }

    private func quotaRow(_ label: String, window: CodexQuotaWindow?, color: Color) -> some View {
        let value = window?.usedPercent.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
        let percent = CodexUsageSummaryFormatter.percent(value)
        let reset = CodexUsageSummaryFormatter.time(window?.resetsAt)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: label)
                Spacer(minLength: 0)
                Text("已用")
                Text(verbatim: percent).frame(width: 35, alignment: .trailing)
                Text(verbatim: reset)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 76, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium))
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.27))
                    if let value, value > 0 {
                        Capsule().fill(color).frame(width: bar.size.width * value / 100)
                    }
                }
            }.frame(height: 3)
        }
        // Match the text's natural descent below the title when the next row
        // follows the flat bottom edge of a progress track.
        .padding(.bottom, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)额度，已用 \(percent)，重置时间 \(reset)")
    }
}
