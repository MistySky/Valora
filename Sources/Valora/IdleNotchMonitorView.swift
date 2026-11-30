import SwiftUI

/// Each section owns a fixed slot inside the player's outer canvas.
struct IdleNotchMonitorView: View {
    let quota: CodexUsageSnapshot?
    let device: AudioDevice?
    var topSafeInset: CGFloat = 0

    var body: some View {
        let visibleQuota = quota?.hasMonitorDetail == true ? quota : nil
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

    private static let remainingColor = Color(red: 0.345, green: 0.839, blue: 0.541)

    private func quotaDetails(_ snapshot: CodexUsageSnapshot) -> some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: 0) {
            // Keep the title close to the divider as the player gains a lyrics row.
            Spacer(minLength: 4).frame(maxHeight: 14)
            Text("Codex").font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 3)
            quotaRow("5 小时", window: snapshot.fiveHour)
            Spacer(minLength: 4)
            quotaRow("每周", window: snapshot.week)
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

    private func quotaRow(_ label: String, window: CodexQuotaWindow?) -> some View {
        let remaining = window?.remainingPercent
        let percent = CodexUsageSummaryFormatter.percent(remaining)
        let reset = CodexUsageSummaryFormatter.time(window?.resetsAt)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: label)
                Spacer(minLength: 0)
                Text("剩余")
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
                    if let remaining, remaining > 0 {
                        Capsule().fill(Self.remainingColor).frame(width: bar.size.width * remaining / 100)
                    }
                }
            }.frame(height: 3)
        }
        // Match the text's natural descent below the title when the next row
        // follows the flat bottom edge of a progress track.
        .padding(.bottom, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)额度，剩余 \(percent)，重置时间 \(reset)")
    }
}
