import SwiftUI
import ReferenceCore

/// The visible labels and VoiceOver share one set of formatted times per update.
struct MediaProgressLabels {
    let elapsed: String
    let trailing: String
    let accessibilityValue: String

    init(elapsed: Double, duration: Double, showRemaining: Bool,
         format: (Double) -> String = MediaProgressLabels.timestamp) {
        guard MediaProgressState.validDuration(duration) else {
            self.elapsed = "-:--"
            trailing = "-:--"
            accessibilityValue = "不可用"
            return
        }
        self.elapsed = format(elapsed)
        let total = format(duration)
        trailing = showRemaining ? "-" + format(duration - elapsed) : total
        accessibilityValue = "\(self.elapsed) / \(total)"
    }

    private static func timestamp(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < Double(Int.max) else { return "-:--" }
        let seconds = Int(value)
        let remainder = seconds % 60
        return "\(seconds / 60):\(remainder < 10 ? "0" : "")\(remainder)"
    }
}

/// 1.7.9 progress style branches (1000f35bc / 1000f260c).
/// Palette extraction and CALayer interpolation still have parity differences.
struct MediaProgressView: View {
    let model: AppModel
    let settings: RevivalSettings
    @ObservedObject private var updates: PlaybackViewUpdates
    @ObservedObject var playback: PlaybackProgress
    let trackWidth: CGFloat
    var translucent=false
    /// Lock-card ink palette; only consulted in the translucent branch.
    var palette: LockCardPalette? = nil
    @State private var progress = MediaProgressState()
    @GestureState private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    init(model: AppModel, settings: RevivalSettings, playback: PlaybackProgress,
         trackWidth: CGFloat, translucent: Bool = false, palette: LockCardPalette? = nil) {
        self.model = model
        self.settings = settings
        self.updates = model.progressUpdates
        self.playback = playback
        self.trackWidth = trackWidth
        self.translucent = translucent
        self.palette = palette
    }
    private var durationIsValid: Bool { MediaProgressState.validDuration(model.duration) }
    private var elapsed: Double { progress.dragValue ?? MediaProgressState.clamp(playback.elapsed,duration:model.duration) }
    private var fraction: Double { durationIsValid ? elapsed / model.duration : 0 }
    private var textColor: Color {
        if isDragging { return .white }
        if translucent { return palette?.secondary ?? .white.opacity(0.7) }
        return .gray.opacity(0.8)
    }
    /// On the lock card the track sits on translucent glass, so `.gray` at 25%
    /// disappears into the material and the remaining part of the song cannot
    /// be read. The original keeps the remainder clearly above the card but well
    /// below the fill (≈1.14× the card versus ≈1.8× for the fill); the
    /// non-translucent player keeps the existing grey track.
    private var trackColor: Color {
        translucent ? (palette?.track ?? .white.opacity(0.16)) : .gray.opacity(0.25)
    }
    private var fillColors: [Color] {
        if translucent { return [textColor] } // Original hasTranslucency branch is monochrome.
        switch settings.musicPreferences.progressStyle {
        case .monochrome: return [isDragging ? .white : .gray.opacity(0.8)]
        case .colored:
            return [model.progressColors.first ?? .gray.opacity(0.8)]
        case .gradient:
            let palette = model.progressColors
            return palette.isEmpty ? [.gray.opacity(0.8)] : palette
        }
    }
    var body: some View {
        let labels = MediaProgressLabels(elapsed: elapsed, duration: model.duration,
                                         showRemaining: settings.showRemainingTime)
        HStack(spacing:9) {
            Text(labels.elapsed)
                .foregroundStyle(textColor).fixedSize()
            GeometryReader { geometry in
                ZStack(alignment:.leading) {
                    Capsule().fill(trackColor)
                    Capsule().fill(LinearGradient(colors:fillColors,startPoint:.leading,endPoint:.trailing))
                        .mask(alignment:.leading) {
                            Capsule().frame(width:max(0,geometry.size.width * fraction))
                        }
                }
                .frame(height:isDragging ? 9:6)
                .frame(maxHeight:.infinity)
                .contentShape(Rectangle())
                .animation(reducedMotion ? nil:.spring(response:0.45,dampingFraction:1),value:isDragging)
                .gesture(DragGesture(minimumDistance:2)
                    .updating($isDragging) { _,state,_ in state = durationIsValid && (model.previewMode || model.playbackSource.canSeek) }
                    .onChanged { value in
                        if durationIsValid, model.previewMode || model.playbackSource.canSeek {
                            model.beginPointerInteraction()
                        }
                        _ = progress.drag(elapsed:playback.elapsed,duration:model.duration,
                            translation:value.translation.width,trackWidth:geometry.size.width)
                    }
                    .onEnded { value in
                        _ = progress.drag(elapsed:playback.elapsed,duration:model.duration,
                            translation:value.translation.width,trackWidth:geometry.size.width)
                        if let target = progress.endDrag(at:ProcessInfo.processInfo.systemUptime) { model.seek(to: target) }
                        model.endPointerInteraction()
                    })
                .simultaneousGesture(SpatialTapGesture().onEnded { value in
                    if let target = progress.tap(x:value.location.x,trackWidth:geometry.size.width,
                        duration:model.duration,at:ProcessInfo.processInfo.systemUptime) {
                        model.seek(to: target)
                    }
                })
            }.frame(height:18)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("播放进度")
                .accessibilityValue(labels.accessibilityValue)
                .accessibilityAdjustableAction { direction in
                    guard durationIsValid else { return }
                    let delta: Double = direction == .increment ? 5:-5
                    model.seek(to: MediaProgressState.clamp(elapsed+delta,duration:model.duration))
                }
            Button {
                settings.showRemainingTime.toggle()
            } label: {
                Text(labels.trailing)
                    .foregroundStyle(textColor).fixedSize()
            }.buttonStyle(.plain)
                .accessibilityLabel(settings.showRemainingTime ? "剩余时间，点击显示总时长":"总时长，点击显示剩余时间")
        }
        .font(.system(size:10,weight:.medium)).monospacedDigit()
        .frame(width:max(1,trackWidth))
        .disabled(!model.hasTrack || !durationIsValid || !(model.previewMode || model.playbackSource.canSeek))
        .onChange(of:isDragging) { _,dragging in
            if !dragging { progress.cancelDrag(); model.endPointerInteraction() }
        }
        .onDisappear { progress.cancelDrag(); model.endPointerInteraction() }
    }
}
