#if VALORA_DEVELOPMENT || VALORA_LYRICS_EXPERIMENT
import AppKit
import Combine
import QuartzCore
import SwiftUI
import ReferenceCore

/// Text rendering backend for the prototype row. The default keeps the
/// original CATextLayer path so the two can be compared side by side.
enum NativeLyricsTextBackend: String, Equatable {
    case coreText
    case swiftUI
}

/// Immutable input for one lyric row frame. The renderer draws only from this
/// value: it never observes `AppModel`, never queries the player and never
/// changes lyric state.
struct NativeLyricsRowSnapshot {
    var identity: LyricsTrackIdentity?
    var contentRevision: UInt64 = 0
    var timeline: LyricTimeline?
    var elapsed: Double
    var sampledAt: Date
    var correctionHold: DateInterval? = nil
    var rate: Double
    var playing: Bool
    var duration: Double
    var width: CGFloat
    var rowHeight: CGFloat = 17
    var accent: NSColor = .white
    var textKern: CGFloat = 0
    var verticalOffset: CGFloat = -2
    var reduceMotion: Bool = false
    var textBackend: NativeLyricsTextBackend = .coreText
    /// When false the host owns the switch presentation (viewport moves) and
    /// the renderer only reports the outgoing static line.
    var switchAnimation: Bool = true

    var playbackClock: LyricsPlaybackClock {
        LyricsPlaybackClock(anchorElapsed: elapsed, anchorDate: sampledAt, rate: rate,
                            playing: playing, correctionHold: correctionHold)
    }
}

/// Frozen outgoing line (images + geometry) for the viewport transition.
struct NativeLyricsStaticLine {
    var lineKey: String
    var base: CGImage
    var accent: CGImage
    var pointSize: CGSize
    var maskWidth: CGFloat
    /// The frozen horizontal viewport width (the old line's clip width).
    var viewportWidth: CGFloat
    var positionX: CGFloat
    var positionY: CGFloat
    var imageScale: CGFloat
}

/// The shipped compact lyric text style, rendered once into a static image.
/// No extra kerning, stroke, weight change or shadow is added.
private struct StaticLyricText: View {
    let text: String
    let color: Color
    /// When set, the text is laid out inside exactly this row height, matching
    /// the production row container instead of inventing a baseline.
    var rowHeight: CGFloat? = nil
    var body: some View {
        let content = Text(text)
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(color)
        if let rowHeight {
            content.frame(height: rowHeight)
        } else {
            content
        }
    }
}

/// Desktop children share their owner's preparer. A standalone row (including
/// the lock card) owns its own. Both allocate the capture host on first use.
@MainActor
final class NativeLyricsTextPreparer {
    private var textHost: NSHostingView<StaticLyricText>?
    private var textHostWindow: NSWindow?
    var isAvailable = true
    private(set) var windowCreations = 0
    private(set) var windowCloses = 0
    private(set) var imageBuilds = 0
    private(set) var hostingLayouts = 0
    private(set) var rootViewUpdates = 0
    private(set) var imageRenderCalls = 0
    var hasHostingWindow: Bool { textHost?.window != nil }
    var debugFailImageRender: Set<Int> = []
    #if VALORA_DEVELOPMENT
    var debugPrepareImages: (() -> (CGImage, CGImage, CGSize)?)?
    #endif

    func prepare(text: String, rowHeight: CGFloat, accent: NSColor,
                 scale: CGFloat) -> (CGImage, CGImage, CGSize)? {
        guard isAvailable else { return nil }
        #if VALORA_DEVELOPMENT
        if let debugPrepareImages { return debugPrepareImages() }
        #endif
        let textHost = prepareWindow()
        textHost.rootView = StaticLyricText(text: text, color: .gray)
        rootViewUpdates += 1
        textHost.frame = CGRect(x: 0, y: 0, width: 900, height: max(1, rowHeight))
        textHost.layoutSubtreeIfNeeded()
        hostingLayouts += 1
        let measured = textHost.fittingSize
        guard measured.width > 0, measured.height > 0 else { return nil }
        let imageSize = CGSize(width: measured.width, height: rowHeight)
        imageRenderCalls = 0
        guard let base = render(StaticLyricText(text: text, color: .gray,
                                                rowHeight: rowHeight),
                                in: textHost, size: imageSize, scale: scale),
              let accentImage = render(StaticLyricText(text: text,
                                                       color: Color(nsColor: accent),
                                                       rowHeight: rowHeight),
                                       in: textHost, size: imageSize, scale: scale) else {
            return nil
        }
        return (base, accentImage, imageSize)
    }

    func close() {
        guard let window = textHostWindow else { return }
        textHostWindow = nil
        textHost?.removeFromSuperview()
        textHost = nil
        window.contentView = nil
        window.close()
        windowCloses += 1
        NativeLyricsRowView.noteCaptureWindowClosed()
    }

    isolated deinit { close() }

    private func prepareWindow() -> NSHostingView<StaticLyricText> {
        if let textHost { return textHost }
        let textHost = NSHostingView(rootView: StaticLyricText(text: "", color: .gray))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 40))
        container.addSubview(textHost)
        let window = NSWindow(contentRect: container.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.contentView = container
        window.orderFrontRegardless()
        textHostWindow = window
        self.textHost = textHost
        windowCreations += 1
        NativeLyricsRowView.noteCaptureWindowCreated()
        return textHost
    }

    private func render(_ view: StaticLyricText, in textHost: NSHostingView<StaticLyricText>,
                        size: CGSize, scale: CGFloat) -> CGImage? {
        imageRenderCalls += 1
        if debugFailImageRender.contains(imageRenderCalls) { return nil }
        textHost.rootView = view
        rootViewUpdates += 1
        textHost.frame = CGRect(origin: .zero, size: size)
        textHost.layoutSubtreeIfNeeded()
        hostingLayouts += 1
        let w = Int(ceil(size.width * scale))
        let h = Int(ceil(size.height * scale))
        guard w > 0, h > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        textHost.cacheDisplay(in: CGRect(origin: .zero, size: size), to: rep)
        imageBuilds += 1
        return rep.cgImage
    }
}

/// Native prototype of the visible lyric row. Not wired into production.
@MainActor
final class NativeLyricsRowView: NSView {
    private let clipLayer = CALayer()
    private let lineContainer = CALayer()
    private let baseLayer = CATextLayer()
    private let accentLayer = CATextLayer()
    private let baseImageLayer = CALayer()
    private let accentImageLayer = CALayer()
    private let maskLayer = CALayer()
    private var localPreparer: NativeLyricsTextPreparer?

    private var snapshot: NativeLyricsRowSnapshot?
    private var line: LyricLine?
    private var metrics: LyricsLineMetrics?
    private var nextLineStart: TimeInterval?
    private var selectedInterval: Range<TimeInterval>?
    #if VALORA_DEVELOPMENT
    private(set) var debugLineLookups = 0
    #endif
    private var finishedFinalWord = false
    private var lineEnd: TimeInterval = 0
    private var textSize: CGSize = .zero

    private var preparedText: String?
    private var preparedKern: CGFloat?
    private var preparedAccent: NSColor?
    private var preparedScale: CGFloat = 0
    private var preparedBackend: NativeLyricsTextBackend?
    private var imagePointSize: CGSize = .zero
    private var imagePixelSize: CGSize = .zero
    private var imageScale: CGFloat = 2
    private var preparedBaseImage: CGImage?
    private var preparedAccentImage: CGImage?
    private var laidOutWidth: CGFloat = -1
    private var laidOutHeight: CGFloat = -1
    private var laidOutOffset: CGFloat = .nan
    private var appliedFill: CGFloat = 0
    private var appliedOffset: CGFloat = 0
    private var appliedOriginX: CGFloat = -1
    private var appliedYOffset: CGFloat = 0
    private var contentOriginX: CGFloat = 0
    private var lastRenderDate = Date(timeIntervalSince1970: 0)
    private var injectedScale: CGFloat?
    /// Desktop keyed children borrow the owner's stable preparation host.
    var textPreparer: NativeLyricsTextPreparer?
    var debugNow: (() -> Date)?
    var debugOffsetOverride: CGFloat?
    /// Geometry probe: vertical offset applied to the content container, used
    /// to observe the renderer's internal viewport clip statically.
    var debugContainerYOffset: CGFloat = 0
    /// Geometry probe: opacity applied to the content container.
    var debugContentOpacity: Double = 1

    private var active = false
    private var stopped = false
    private var retired = false
    private weak var displayPower: LyricsDisplayPower?
    private var powerObservation: AnyCancellable?
    private var displaysAsleep = false
    private var hasRenderedLine = false
    private var boundaryWake: Timer?
    private var boundaryDeadlineUptime: TimeInterval?
    private var isRegisteredForFrames = false
    var onLineChange: ((LyricLine?) -> Void)?
    /// Desktop keyed presentation: called before this view rewrites the old
    /// line. Returning true means the owner has frozen this view and will
    /// publish a new keyed child; this view must not switch/draw again.
    var onLineChangeWillApply: ((LyricLine?, NativeLyricsStaticLine?) -> Bool)?
    var onRenderFailure: (() -> Void)?
    var onContentWidthChange: ((CGFloat) -> Void)?
    var onSwitchOutgoing: ((NativeLyricsStaticLine?) -> Void)?

    private var switchGeneration: UInt64 = 0
    private var outgoingLayer: CALayer?
    private var outgoingGeneration: UInt64 = 0

    private(set) var imageRenderFailed = false
    private(set) var imageRenderFailures = 0
    var imageRenderCalls: Int { localPreparer?.imageRenderCalls ?? 0 }
    var debugFailImageRender: Set<Int> = []
    private var retryImagesOnNextSync = false

    var debugLine: LyricLine? { line }
    var debugFill: CGFloat { appliedFill }
    var debugOffset: CGFloat { appliedOffset }
    var debugLineEnd: TimeInterval { lineEnd }
    var debugTextWidth: CGFloat { textSize.width }
    var debugAccentColor: NSColor? { preparedAccent }
    var debugContentsScale: CGFloat { baseLayer.contentsScale }
    var debugTextFrameY: CGFloat { baseLayer.frame.minY }
    var debugLineKey: String { lastLineKey }
    var debugOutgoingLayers: Int { clipLayer.sublayers?.filter { $0 !== lineContainer }.count ?? 0 }
    var debugHasBoundaryWake: Bool { boundaryWake != nil }
    var debugBoundaryDelay: TimeInterval? {
        boundaryDeadlineUptime.map { max(0, $0 - ProcessInfo.processInfo.systemUptime) }
    }
    var debugIsClockRunning: Bool { NativeLyricsRowClock.shared.isRegistered(self) }
    var debugNeedsContinuousFrames: Bool { needsContinuousFrames }
    var debugLastRenderDate: Date { lastRenderDate }
    var debugBackend: NativeLyricsTextBackend { snapshot?.textBackend ?? .coreText }
    var debugUsesImageContents: Bool { !baseImageLayer.isHidden && baseImageLayer.contents != nil }
    var debugImagePointSize: CGSize { imagePointSize }
    var debugImagePixelSize: CGSize { imagePixelSize }
    var debugImageByteEstimate: Int {
        Int(imagePixelSize.width * imagePixelSize.height * 4)
            * (accentImageLayer.contents == nil ? 1 : 2)
    }
    var debugOutgoingHasImage: Bool {
        clipLayer.sublayers?.contains { layer in
            layer !== lineContainer && layer.sublayers?.contains { $0.contents != nil } == true
        } ?? false
    }
    var debugHostingViewInWindow: Bool { localPreparer?.hasHostingWindow == true }
    #if VALORA_DEVELOPMENT
    var debugHasTimeline: Bool { snapshot?.timeline != nil }
    #endif
    var debugImageRenderFailed: Bool { imageRenderFailed }
    var debugContainerPosition: CGPoint { lineContainer.position }
    var debugImageLayerPosition: CGPoint { baseImageLayer.position }
    var debugHasActiveSwitchAnimation: Bool {
        (lineContainer.animationKeys()?.isEmpty == false) || (outgoingLayer != nil)
    }
    var debugHasOutgoing: Bool { outgoingLayer != nil }

    private(set) var frameTicks = 0
    private(set) var maskUpdates = 0
    private(set) var textBuilds = 0
    private(set) var layoutPasses = 0
    private(set) var lineSwitchAnimations = 0
    private(set) var lastLineKey = ""
    var imageBuilds: Int { localPreparer?.imageBuilds ?? 0 }
    var hostingLayouts: Int { localPreparer?.hostingLayouts ?? 0 }
    var rootViewUpdates: Int { localPreparer?.rootViewUpdates ?? 0 }
    var captureWindowCreations: Int { localPreparer?.windowCreations ?? 0 }
    var captureWindowCloses: Int { localPreparer?.windowCloses ?? 0 }
    /// Diagnostics-only counters; cheap integers, no rendering work.
    var diagnosticRole = "unknown"
    #if VALORA_LYRICS_EXPERIMENT
    var lastAppliedInput: NativeLyricsAppliedKey?
    #endif
    var diagnosticActive: Bool { active }
    var diagnosticStopped: Bool { stopped }
    var diagnosticPlaying: Bool { snapshot?.playing ?? false }
    var diagnosticRate: Double { snapshot?.rate ?? 0 }
    var diagnosticRetired: Bool { retired }
    var diagnosticHiddenForTransition: Bool { isHidden }
    private(set) var applyCount = 0
    private(set) var applyRequestCount = 0
    private(set) var applySkippedCount = 0
    private(set) var clockTickCount = 0
    private(set) var offsetChangeCount = 0
    private(set) var caTransactionAttempts = 0
    private(set) var caTransactionCommits = 0
    private(set) var stopCount = 0
    private(set) var resumeCount = 0
    private(set) var switchCount = 0
    static private(set) var liveCaptureWindows = 0
    static var debugLiveCaptureWindows: Int { liveCaptureWindows }
    fileprivate static func noteCaptureWindowCreated() { liveCaptureWindows += 1 }
    fileprivate static func noteCaptureWindowClosed() {
        liveCaptureWindows = max(0, liveCaptureWindows - 1)
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.isGeometryFlipped = true
        clipLayer.isGeometryFlipped = true
        clipLayer.masksToBounds = true
        lineContainer.isGeometryFlipped = true
        layer?.addSublayer(clipLayer)
        clipLayer.addSublayer(lineContainer)
        lineContainer.addSublayer(baseLayer)
        lineContainer.addSublayer(accentLayer)
        baseLayer.foregroundColor = NSColor.gray.cgColor
        lineContainer.anchorPoint = .zero
        lineContainer.position = .zero
        maskLayer.anchorPoint = .zero
        maskLayer.position = .zero
        accentLayer.mask = maskLayer
        maskLayer.backgroundColor = NSColor.white.cgColor
        baseLayer.contentsScale = 2
        accentLayer.contentsScale = 2
        baseImageLayer.isHidden = true
        accentImageLayer.isHidden = true
        for layer in [baseImageLayer, accentImageLayer] {
            layer.anchorPoint = .zero
            layer.position = .zero
            layer.contentsGravity = .resize
            lineContainer.addSublayer(layer)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The window's SwiftUI update can be deferred while displays sleep.
    /// Stop both native timers synchronously without ending a presentation
    /// or changing the row's independent visibility and transition state.
    func bindDisplayPower(_ power: LyricsDisplayPower) {
        guard !retired, displayPower !== power else { return }
        displayPower = power
        powerObservation = power.$asleep.sink { [weak self] asleep in
            guard let self, !self.retired, self.displaysAsleep != asleep else { return }
            self.displaysAsleep = asleep
            if asleep {
                self.cancelClockWork()
            } else if self.active {
                self.update(at: self.currentDisplayTime())
            }
        }
    }

    func setActive(_ value: Bool) {
        guard !retired else { return }
        let wasActive = active
        active = value
        stopped = !value
        if value {
            if !wasActive { resumeCount += 1 }
        } else {
            stopCount += 1
        }
        guard value else { shutDownClocks(); return }
        if !wasActive { update(at: currentDisplayTime()) }
        synchronizeClock(force: !wasActive)
    }

    func noteApplyRequest() { applyRequestCount += 1 }
    func noteApplySkipped() { applySkippedCount += 1 }

    func apply(_ snapshot: NativeLyricsRowSnapshot) {
        guard !retired else { return }
        applyCount += 1
        let previous = self.snapshot
        self.snapshot = snapshot
        stopped = false
        if previous?.identity != snapshot.identity {
            switchGeneration &+= 1
        }
        retryImagesOnNextSync = true
        update(at: displayTime(for: snapshot), snapshotChanged: true)
        retryImagesOnNextSync = false
    }

    func render(at date: Date) { update(at: date) }

    /// Freeze this presentation for a SwiftUI removal transition. Layer
    /// contents/highlight/offset stay exactly where they were; all clocks and
    /// future applies are stopped. The owner keeps the view alive through the
    /// keyed child transition and releases it afterwards.
    func retireForTransition() {
        guard !retired else { return }
        retired = true
        active = false
        stopped = true
        powerObservation = nil
        displayPower = nil
        displaysAsleep = false
        cancelClockWork()
        // The removal transition owns the rendered line, never the whole
        // track. A retired child will not select another line.
        snapshot?.timeline = nil
        onLineChange = nil
        onSwitchOutgoing = nil
        onContentWidthChange = nil
        onRenderFailure = nil
        onLineChangeWillApply = nil
    }


    /// Geometry probe: move the content container and redraw immediately.
    func debugSetContainerYOffset(_ value: CGFloat) {
        debugContainerYOffset = value
        render(at: lastRenderDate)
    }

    /// Isolated harness: pretend the surface moved to another backing scale.
    func debugSetBackingScale(_ scale: CGFloat) {
        guard !retired else { return }
        injectedScale = scale
        guard let snapshot else { return }
        synchronizeDrawing(snapshot)
    }

    private func currentDisplayTime() -> Date { debugNow?() ?? Date() }

    private func displayTime(for snapshot: NativeLyricsRowSnapshot) -> Date {
        _ = snapshot
        return currentDisplayTime()
    }

    private func update(at date: Date, snapshotChanged: Bool = false) {
        guard !retired else { return }
        lastRenderDate = date
        guard let snapshot else { return }
        frameTicks += 1
        let elapsed = snapshot.playbackClock.elapsed(at: date)
        // Reuse only the selected line of this immutable input. A replacement
        // can change words or the successor even with the same track and count.
        if snapshotChanged || selectedInterval?.contains(elapsed) != true {
            #if VALORA_DEVELOPMENT
            debugLineLookups += 1
            #endif
            let nextLine = snapshot.timeline?.line(at: elapsed)
            if nextLine != line {
                if hasRenderedLine, let handoff = onLineChangeWillApply,
                   handoff(nextLine, frozenImageLine()) {
                    selectedInterval = nil
                    return
                }
                switchLine(to: nextLine, snapshot: snapshot)
                hasRenderedLine = true
            } else if snapshotChanged {
                refreshLineEnd(snapshot)
            }
        }
        synchronizeDrawing(snapshot)
        draw(at: elapsed)
        synchronizeClock()
    }

    private func switchLine(to nextLine: LyricLine?, snapshot: NativeLyricsRowSnapshot) {
        switchCount += 1
        let outgoingStatic = snapshot.switchAnimation ? nil : frozenImageLine()
        let outgoing: CALayer? = snapshot.switchAnimation && (line != nil && nextLine != nil)
            ? snapshotOfLine() : nil
        line = nextLine
        metrics = nextLine.map { LyricsLineMetrics(line: $0) }
        lastLineKey = nextLine.map { "\($0.start)-\($0.text)" } ?? ""
        buildTextLayers(snapshot: snapshot)
        refreshLineEnd(snapshot)
        if let outgoing {
            animateSwitch(outgoing: outgoing, snapshot: snapshot)
        }
        if !snapshot.switchAnimation {
            onSwitchOutgoing?(outgoingStatic)
        }
        onLineChange?(nextLine)
    }

    private func refreshLineEnd(_ snapshot: NativeLyricsRowSnapshot) {
        selectedInterval = nil
        guard let line else {
            nextLineStart = nil
            lineEnd = 0
            return
        }
        nextLineStart = LyricsLineFrameCache.nextStart(in: snapshot.timeline?.lines ?? [],
                                                       after: line.start)
        if snapshot.timeline?.hasOrderedStarts == true {
            // Last-line scrolling can end before playback. Selection lasts
            // until a real successor, not until the visual fallback deadline.
            selectedInterval = line.start..<(nextLineStart ?? .infinity)
        }
        lineEnd = nextLineStart ?? max(line.start + 8,
                                       snapshot.duration > line.start ? snapshot.duration : line.start + 8)
    }

    private func draw(at elapsed: TimeInterval) {
        guard let snapshot, let line, let metrics else { return }
        let current = metrics.currentWord(at: elapsed)
        // Always draw the final 100% sample. Only the tail with no successor
        // can retire its clock. A new anchor (including seek) re-evaluates it.
        finishedFinalWord = nextLineStart == nil && current?.fraction == 1
            && current?.index == line.words.count - 1
        let fill = LyricsLineLayout.fillWidth(
            prefixWidth: current.map { metrics.prefixes[safe: $0.index] ?? 0 } ?? 0,
            currentWordWidth: current.map { metrics.wordWidths[safe: $0.index] ?? 0 } ?? 0,
            fraction: current?.fraction ?? 0,
            totalWidth: metrics.totalWidth)
        let fillContainer = metrics.totalWidth > snapshot.width
        let offset: CGFloat
        if fillContainer, let current, current.index < metrics.prefixes.count {
            offset = LyricsLineLayout.followingOffset(
                prefixWidth: metrics.prefixes[current.index],
                currentWordWidth: metrics.wordWidths[current.index],
                fraction: current.fraction, totalWidth: metrics.totalWidth,
                availableWidth: snapshot.width)
        } else if fillContainer, line.words.isEmpty, lineEnd > line.start {
            let raw = min(1, max(0, (elapsed - line.start) / (lineEnd - line.start)))
            let hold = 0.15
            let progress = max(0, min(1, (raw - hold) / (1 - hold)))
            offset = LyricsLineLayout.lineOnlyOffset(progress: progress,
                                                     totalWidth: metrics.totalWidth,
                                                     availableWidth: snapshot.width)
        } else {
            offset = 0
        }
        let renderOffset = debugOffsetOverride ?? offset
        caTransactionAttempts += 1
        let fillChanged = fill != appliedFill
        let opacityChanged = lineContainer.opacity != Float(debugContentOpacity)
        let positionChanged = renderOffset != appliedOffset || contentOriginX != appliedOriginX
            || debugContainerYOffset != appliedYOffset
        // Keep the clock and all frame calculations unchanged. When none of
        // this draw's layer writes would run, there is no transaction to submit.
        guard fillChanged || opacityChanged || positionChanged else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if fillChanged {
            maskLayer.bounds = CGRect(x: 0, y: 0, width: max(0, fill), height: textSize.height)
            appliedFill = fill
            maskUpdates += 1
        }
        if opacityChanged {
            lineContainer.opacity = Float(debugContentOpacity)
        }
        if positionChanged {
            lineContainer.position = CGPoint(x: contentOriginX - renderOffset,
                                             y: debugContainerYOffset)
            appliedOffset = renderOffset
            appliedOriginX = contentOriginX
            appliedYOffset = debugContainerYOffset
            offsetChangeCount += 1
        }
        caTransactionCommits += 1
        CATransaction.commit()
    }

    // MARK: - Invalidation

    private func synchronizeDrawing(_ snapshot: NativeLyricsRowSnapshot) {
        if imageRenderFailed, retryImagesOnNextSync {
            buildTextLayers(snapshot: snapshot)
            return
        }
        let scale = injectedScale ?? window?.backingScaleFactor ?? 2
        let text = line?.text ?? ""
        let backend = snapshot.textBackend
        let accentChanged = !(snapshot.accent.isEqual(preparedAccent))
        let textChanged = backend == .swiftUI
            ? text != preparedText
            : (text != preparedText || snapshot.textKern != preparedKern)
        let backendChanged = preparedBackend != backend
        // An empty SwiftUI row has no text images to recapture at a new scale.
        let scaleChanged = scale != preparedScale && (backend != .swiftUI || !text.isEmpty)
        if backendChanged || textChanged {
            buildTextLayers(snapshot: snapshot)
        } else if accentChanged {
            if backend == .swiftUI {
                buildTextLayers(snapshot: snapshot)
            } else {
                accentLayer.string = attributed(for: text, color: snapshot.accent,
                                                kern: snapshot.textKern)
                preparedAccent = snapshot.accent
            }
        } else if scaleChanged {
            if backend == .swiftUI {
                buildTextLayers(snapshot: snapshot)
            } else {
                preparedScale = scale
                baseLayer.contentsScale = scale
                accentLayer.contentsScale = scale
                maskLayer.contentsScale = scale
            }
        }
        if snapshot.width != laidOutWidth || snapshot.rowHeight != laidOutHeight
            || snapshot.verticalOffset != laidOutOffset {
            layoutLine(snapshot)
        }
    }

    private func buildTextLayers(snapshot: NativeLyricsRowSnapshot) {
        let text = line?.text ?? ""
        if text.isEmpty {
            clearTextVisuals()
            preparedText = text
            preparedKern = snapshot.textKern
            preparedAccent = snapshot.accent
            preparedBackend = snapshot.textBackend
            onContentWidthChange?(0)
            textBuilds += 1
            layoutLine(snapshot)
            return
        }
        switch snapshot.textBackend {
        case .coreText: buildCoreTextLayers(snapshot)
        case .swiftUI: buildTextImages(snapshot)
        }
        preparedBackend = snapshot.textBackend
        textBuilds += 1
        layoutLine(snapshot)
    }

    private func clearTextVisuals() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseLayer.string = nil
        accentLayer.string = nil
        baseLayer.isHidden = true
        accentLayer.isHidden = true
        baseImageLayer.contents = nil
        accentImageLayer.contents = nil
        baseImageLayer.isHidden = true
        accentImageLayer.isHidden = true
        preparedBaseImage = nil
        preparedAccentImage = nil
        maskLayer.bounds = .zero
        lineContainer.removeAllAnimations()
        lineContainer.position = .zero
        textSize = .zero
        imagePointSize = .zero
        imagePixelSize = .zero
        appliedFill = 0
        appliedOffset = 0
        appliedOriginX = -1
        CATransaction.commit()
    }

    private func buildCoreTextLayers(_ snapshot: NativeLyricsRowSnapshot) {
        let text = line?.text ?? ""
        if preparedBackend == .swiftUI {
            baseImageLayer.contents = nil
            accentImageLayer.contents = nil
            preparedBaseImage = nil
            preparedAccentImage = nil
            localPreparer?.close()
        }
        baseLayer.isHidden = false
        accentLayer.isHidden = false
        baseImageLayer.isHidden = true
        accentImageLayer.isHidden = true
        accentImageLayer.mask = nil
        accentLayer.mask = maskLayer
        baseLayer.string = attributed(for: text, color: .gray, kern: snapshot.textKern)
        accentLayer.string = attributed(for: text, color: snapshot.accent, kern: snapshot.textKern)
        for layer in [baseLayer, accentLayer] {
            layer.isWrapped = false
            layer.truncationMode = .none
            layer.alignmentMode = .left
        }
        let scale = injectedScale ?? window?.backingScaleFactor ?? 2
        preparedScale = scale
        baseLayer.contentsScale = scale
        accentLayer.contentsScale = scale
        maskLayer.contentsScale = scale
        textSize = (baseLayer.string as? NSAttributedString)?.size() ?? .zero
        onContentWidthChange?(textSize.width)
        imagePointSize = .zero
        imagePixelSize = .zero
        preparedText = text
        preparedKern = snapshot.textKern
        preparedAccent = snapshot.accent
    }

    private func buildTextImages(_ snapshot: NativeLyricsRowSnapshot) {
        let scale = injectedScale ?? window?.backingScaleFactor ?? 2
        let preparer: NativeLyricsTextPreparer
        if let textPreparer {
            // An invalidated desktop owner must not trigger fallback or open
            // a local capture window during a late host update.
            guard textPreparer.isAvailable else { return }
            preparer = textPreparer
        } else {
            preparer = localPreparer ?? NativeLyricsTextPreparer()
            localPreparer = preparer
        }
        preparer.debugFailImageRender = debugFailImageRender
        guard let images = preparer.prepare(text: line?.text ?? "", rowHeight: snapshot.rowHeight,
                                            accent: snapshot.accent, scale: scale) else {
            failTextImages(snapshot, reason: "image capture failed")
            return
        }
        installTextImages(base: images.0, accent: images.1, imageSize: images.2,
                          scale: scale, snapshot: snapshot)
    }

    private func installTextImages(base: CGImage, accent: CGImage, imageSize: CGSize,
                                   scale: CGFloat, snapshot: NativeLyricsRowSnapshot) {
        if preparedBackend == .coreText {
            baseLayer.string = nil
            accentLayer.string = nil
        }
        baseLayer.isHidden = true
        accentLayer.isHidden = true
        baseImageLayer.isHidden = false
        accentImageLayer.isHidden = false
        accentLayer.mask = nil
        accentImageLayer.mask = maskLayer
        preparedBaseImage = base
        preparedAccentImage = accent
        baseImageLayer.contents = base
        baseImageLayer.contentsScale = scale
        baseImageLayer.bounds = CGRect(origin: .zero, size: imageSize)
        accentImageLayer.contents = accent
        accentImageLayer.contentsScale = scale
        accentImageLayer.bounds = CGRect(origin: .zero, size: imageSize)
        maskLayer.contentsScale = scale
        imageScale = scale
        textSize = imageSize
        onContentWidthChange?(imageSize.width)
        imagePointSize = imageSize
        imagePixelSize = CGSize(width: ceil(imageSize.width * scale),
                                height: ceil(imageSize.height * scale))
        preparedScale = scale
        preparedText = line?.text ?? ""
        preparedKern = snapshot.textKern
        preparedAccent = snapshot.accent
        imageRenderFailed = false
    }

    private func failTextImages(_ snapshot: NativeLyricsRowSnapshot, reason: String) {
        imageRenderFailed = true
        imageRenderFailures += 1
        clearTextVisuals()
        switchGeneration &+= 1
        outgoingLayer?.removeFromSuperlayer()
        outgoingLayer = nil
        preparedText = line?.text ?? ""
        preparedKern = snapshot.textKern
        preparedAccent = snapshot.accent
        preparedBackend = snapshot.textBackend
        retryImagesOnNextSync = false
        onRenderFailure?()
        NSLog("NativeLyricsRow: SwiftUI text image preparation failed (%@)", reason)
    }

    private func attributed(for text: String, color: NSColor, kern: CGFloat) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .kern: kern,
            .foregroundColor: color
        ])
    }

    private func layoutLine(_ snapshot: NativeLyricsRowSnapshot, onlyIfNeeded: Bool = false) {
        let usesImages = snapshot.textBackend == .swiftUI
        let h = min(snapshot.rowHeight, max(textSize.height, 1))
        let y = usesImages ? 0 : (snapshot.rowHeight - h) / 2 + snapshot.verticalOffset
        contentOriginX = textSize.width > snapshot.width ? 0
            : max(0, (snapshot.width - textSize.width) / 2)
        let position = CGPoint(x: contentOriginX - appliedOffset, y: 0)
        let maskBounds = CGRect(x: 0, y: 0, width: max(0, appliedFill), height: max(1, h))
        // Text rebuilds always lay out the new layers. Between rebuilds only
        // drawing can move the container or change the mask's model bounds.
        if onlyIfNeeded, snapshot.width == laidOutWidth, snapshot.rowHeight == laidOutHeight,
           snapshot.verticalOffset == laidOutOffset, lineContainer.position == position,
           maskLayer.bounds == maskBounds { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipLayer.frame = CGRect(x: 0, y: 0, width: max(1, snapshot.width), height: snapshot.rowHeight)
        lineContainer.frame = CGRect(x: 0, y: 0, width: max(1, textSize.width), height: max(1, h))
        lineContainer.position = position
        appliedOriginX = contentOriginX
        let frame = CGRect(x: 0, y: y, width: max(1, textSize.width), height: max(1, h))
        baseLayer.frame = frame
        accentLayer.frame = frame
        for layer in [baseImageLayer, accentImageLayer] {
            layer.bounds = CGRect(origin: .zero, size: textSize)
            layer.position = CGPoint(x: 0, y: y)
        }
        maskLayer.bounds = maskBounds
        CATransaction.commit()
        laidOutWidth = snapshot.width
        laidOutHeight = snapshot.rowHeight
        laidOutOffset = snapshot.verticalOffset
        layoutPasses += 1
    }

    override func layout() {
        super.layout()
        guard !retired, let snapshot else { return }
        layoutLine(snapshot, onlyIfNeeded: true)
        update(at: max(lastRenderDate, currentDisplayTime()))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !retired, window?.backingScaleFactor != preparedScale else { return }
        if let snapshot {
            synchronizeDrawing(snapshot)
            layoutLine(snapshot, onlyIfNeeded: true)
            draw(at: snapshot.playbackClock.elapsed(at: currentDisplayTime()))
        }
    }

    // MARK: - Line switch animation

    private func snapshotOfLine() -> CALayer? {
        if snapshot?.textBackend == .swiftUI { return snapshotOfImageLine() }
        guard let base = baseLayer.string as? NSAttributedString,
              let accent = accentLayer.string as? NSAttributedString else { return nil }
        let container = CALayer()
        container.isGeometryFlipped = true
        container.anchorPoint = .zero
        container.bounds = CGRect(x: 0, y: 0, width: max(1, textSize.width),
                                  height: max(1, textSize.height))
        container.position = CGPoint(x: contentOriginX - appliedOffset, y: 0)
        let outBase = CATextLayer()
        let outAccent = CATextLayer()
        for (layer, string) in [(outBase, base), (outAccent, accent)] {
            layer.string = string
            layer.isWrapped = false
            layer.truncationMode = .none
            layer.alignmentMode = .left
            layer.contentsScale = baseLayer.contentsScale
            layer.frame = baseLayer.frame
            container.addSublayer(layer)
        }
        let mask = CALayer()
        mask.anchorPoint = .zero
        mask.position = .zero
        mask.backgroundColor = NSColor.white.cgColor
        mask.bounds = maskLayer.bounds
        outAccent.mask = mask
        return container
    }

    private func snapshotOfImageLine() -> CALayer? {
        guard let base = baseImageLayer.contents, let accent = accentImageLayer.contents else {
            return nil
        }
        let container = CALayer()
        container.isGeometryFlipped = true
        container.anchorPoint = .zero
        container.bounds = CGRect(origin: .zero, size: textSize)
        container.position = CGPoint(x: contentOriginX - appliedOffset, y: 0)
        let outBase = CALayer()
        let outAccent = CALayer()
        for (layer, contents) in [(outBase, base), (outAccent, accent)] {
            layer.anchorPoint = .zero
            layer.contents = contents
            layer.contentsScale = imageScale
            layer.contentsGravity = .resize
            layer.bounds = CGRect(origin: .zero, size: textSize)
            layer.position = baseImageLayer.position
            container.addSublayer(layer)
        }
        let mask = CALayer()
        mask.anchorPoint = .zero
        mask.position = .zero
        mask.backgroundColor = NSColor.white.cgColor
        mask.bounds = maskLayer.bounds
        outAccent.mask = mask
        return container
    }

    private func frozenImageLine() -> NativeLyricsStaticLine? {
        guard let base = preparedBaseImage, let accent = preparedAccentImage,
              !lastLineKey.isEmpty else { return nil }
        return NativeLyricsStaticLine(lineKey: lastLineKey, base: base, accent: accent,
                                      pointSize: textSize,
                                      maskWidth: maskLayer.bounds.width,
                                      viewportWidth: max(1, clipLayer.bounds.width),
                                      positionX: lineContainer.position.x,
                                      positionY: lineContainer.position.y,
                                      imageScale: imageScale)
    }

    private func animateSwitch(outgoing: CALayer, snapshot: NativeLyricsRowSnapshot) {
        switchGeneration &+= 1
        let generation = switchGeneration
        lineSwitchAnimations += 1
        outgoingLayer?.removeFromSuperlayer()
        outgoing.removeFromSuperlayer()
        clipLayer.addSublayer(outgoing)
        outgoingLayer = outgoing
        outgoingGeneration = generation
        let duration: CFTimeInterval = 0.2
        let timing = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.opacity = 0
        outgoing.transform = CATransform3DMakeTranslation(0, -26, 0)
        lineContainer.opacity = 1
        lineContainer.transform = CATransform3DIdentity
        CATransaction.commit()
        let outMove = CABasicAnimation(keyPath: "transform.translation.y")
        outMove.fromValue = 0
        outMove.toValue = -26
        outMove.duration = duration
        outMove.timingFunction = timing
        let outFade = CABasicAnimation(keyPath: "opacity")
        outFade.fromValue = 1
        outFade.toValue = 0
        outFade.duration = duration
        outFade.timingFunction = timing
        let inMove = CABasicAnimation(keyPath: "transform.translation.y")
        inMove.fromValue = 26
        inMove.toValue = 0
        inMove.duration = duration
        inMove.timingFunction = timing
        let inFade = CABasicAnimation(keyPath: "opacity")
        inFade.fromValue = 0
        inFade.toValue = 1
        inFade.duration = duration
        inFade.timingFunction = timing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.add(outMove, forKey: "switchOutMove")
        outgoing.add(outFade, forKey: "switchOutFade")
        lineContainer.add(inMove, forKey: "switchInMove")
        lineContainer.add(inFade, forKey: "switchInFade")
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, generation == self.switchGeneration,
                      self.outgoingGeneration == generation else { return }
                self.outgoingLayer?.removeFromSuperlayer()
                self.outgoingLayer = nil
                self.lineContainer.removeAnimation(forKey: "switchInMove")
                self.lineContainer.removeAnimation(forKey: "switchInFade")
                guard self.active, !self.stopped else { return }
                self.update(at: max(self.currentDisplayTime(), self.lastRenderDate))
            }
        }
        _ = snapshot
    }

    // MARK: - Clock

    private var needsContinuousFrames: Bool {
        guard !displaysAsleep, let snapshot, let line, let metrics else { return false }
        guard snapshot.playing, snapshot.rate > 0 else { return false }
        if !line.words.isEmpty { return !finishedFinalWord }
        return metrics.totalWidth > snapshot.width
    }

    private func synchronizeClock(force: Bool = false) {
        if active && needsContinuousFrames {
            guard !isRegisteredForFrames else { return }
            boundaryWake?.invalidate()
            boundaryWake = nil
            boundaryDeadlineUptime = nil
            isRegisteredForFrames = true
            NativeLyricsRowClock.shared.register(self)
            return
        }
        unregisterFromFrameClock()
        guard active, let deadline = computedBoundaryDeadlineUptime() else {
            boundaryWake?.invalidate()
            boundaryWake = nil
            boundaryDeadlineUptime = nil
            return
        }
        if !force, let current = boundaryDeadlineUptime,
           abs(current - deadline) < 0.02, boundaryWake != nil {
            return
        }
        boundaryWake?.invalidate()
        boundaryDeadlineUptime = deadline
        let delay = max(0.02, deadline - ProcessInfo.processInfo.systemUptime)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.boundaryFired() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        boundaryWake = timer
    }

    private func computedBoundaryDeadlineUptime() -> TimeInterval? {
        guard !displaysAsleep, let snapshot, snapshot.playing, snapshot.rate > 0,
              let timeline = snapshot.timeline else { return nil }
        let now = currentDisplayTime()
        let clock = snapshot.playbackClock
        let elapsedNow = clock.elapsed(at: now)
        // The final line's scrolling fallback is not a real wake boundary.
        let boundary = line == nil
            ? Self.nextStart(in: timeline.lines, atOrAfter: elapsedNow)
            : nextLineStart
        guard let boundary, let delay = clock.delay(until: boundary, from: now) else { return nil }
        return ProcessInfo.processInfo.systemUptime + delay
    }

    private func cancelClockWork() {
        boundaryWake?.invalidate()
        boundaryWake = nil
        boundaryDeadlineUptime = nil
        unregisterFromFrameClock()
    }

    private func shutDownClocks() {
        cancelClockWork()
        switchGeneration &+= 1
        outgoingLayer?.removeFromSuperlayer()
        outgoingLayer = nil
        lineContainer.removeAllAnimations()
    }

    private func unregisterFromFrameClock() {
        guard isRegisteredForFrames else { return }
        isRegisteredForFrames = false
        NativeLyricsRowClock.shared.unregister(self)
    }

    private func boundaryFired() {
        boundaryWake = nil
        boundaryDeadlineUptime = nil
        guard active, !stopped, !displaysAsleep, snapshot != nil else { return }
        update(at: currentDisplayTime())
    }

    static func nextStart(in lines: [LyricLine], atOrAfter elapsed: TimeInterval) -> TimeInterval? {
        guard !lines.isEmpty else { return nil }
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].start >= elapsed { high = mid } else { low = mid + 1 }
        }
        return low < lines.count ? lines[low].start : nil
    }

    func frozenTransitionLine() -> NativeLyricsStaticLine? { frozenImageLine() }

    func stop() {
        retireForTransition()
        active = false
        stopped = true
        stopCount += 1
        shutDownClocks()
        // AppKit can lay out a dismantled view again. Drop the input before
        // releasing the capture host so that layout cannot rebuild old text.
        if snapshot != nil {
            snapshot = nil
            clearTextVisuals()
        }
        line = nil
        metrics = nil
        lastLineKey = ""
        nextLineStart = nil
        selectedInterval = nil
        lineEnd = 0
        finishedFinalWord = false
        hasRenderedLine = false
        preparedText = nil
        preparedKern = nil
        preparedAccent = nil
        preparedBackend = nil
        imageRenderFailed = false
        retryImagesOnNextSync = false
        #if VALORA_LYRICS_EXPERIMENT
        lastAppliedInput = nil
        #endif
        // The representable rewires a reused child before the next apply.
        // Only the desktop owner can close a borrowed preparer.
        textPreparer = nil
        localPreparer?.close()
        // `stop()` is also the explicit teardown used by isolated tests; a
        // later setActive/apply may legitimately prepare this view again.
        // Transition retirement remains irreversible until this teardown.
        retired = false
        isHidden = false
    }

    isolated deinit {
        cancelClockWork()
    }

    fileprivate func clockTick() {
        clockTickCount += 1
        guard active, !stopped, needsContinuousFrames else { return }
        update(at: currentDisplayTime())
    }
}

/// One shared 30Hz clock for every prototype row.
@MainActor
final class NativeLyricsRowClock {
    static let shared = NativeLyricsRowClock()
    static let interval: TimeInterval = 1.0 / 30.0
    private var entries: [ObjectIdentifier: WeakView] = [:]
    private var timer: Timer?
    #if VALORA_DEVELOPMENT
    private(set) var debugRegistrationCount = 0
    private(set) var debugDispatchSnapshots = 0
    func debugFire() { fire() }
    #endif

    private struct WeakView { weak var view: NativeLyricsRowView? }

    fileprivate func register(_ view: NativeLyricsRowView) {
        entries[ObjectIdentifier(view)] = WeakView(view: view)
        #if VALORA_DEVELOPMENT
        debugRegistrationCount += 1
        #endif
        startIfNeeded()
    }

    fileprivate func unregister(_ view: NativeLyricsRowView) {
        entries.removeValue(forKey: ObjectIdentifier(view))
        if entries.isEmpty { stop() }
    }

    func isRegistered(_ view: NativeLyricsRowView) -> Bool {
        entries[ObjectIdentifier(view)]?.view === view
    }

    private func startIfNeeded() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { NativeLyricsRowClock.shared.fire() }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func fire() {
        // With one row a strong local keeps exactly the original recipient
        // alive, even if that tick replaces it. No temporary array is needed.
        if entries.count == 1, let only = entries.values.first?.view {
            only.clockTick()
            return
        }
        // A tick can retire a row and register its successor during dispatch.
        #if VALORA_DEVELOPMENT
        debugDispatchSnapshots += 1
        #endif
        let views = entries.values.compactMap(\.view)
        if views.count != entries.count {
            entries = entries.filter { $0.value.view != nil }
        }
        guard !views.isEmpty else { stop(); return }
        for view in views { view.clockTick() }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

#if VALORA_DEVELOPMENT
/// Debug-only SwiftUI wrapper so the prototype can be mounted in isolation.
struct NativeLyricsRowPreview: View {
    let snapshot: NativeLyricsRowSnapshot
    var active: Bool = true
    @State private var currentLine: LyricLine?
    var body: some View {
        NativeLyricsRowRepresentable(snapshot: snapshot, active: active, line: $currentLine)
            .frame(width: max(1, snapshot.width), height: snapshot.rowHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(currentLine?.text
                                ?? snapshot.timeline?.line(at: snapshot.elapsed)?.text
                                ?? "歌词")
            .accessibilityIdentifier("compact.lyrics.native-preview")
    }
}

private struct NativeLyricsRowRepresentable: NSViewRepresentable {
    let snapshot: NativeLyricsRowSnapshot
    let active: Bool
    @Binding var line: LyricLine?
    func makeNSView(context: Context) -> NativeLyricsRowView {
        let view = NativeLyricsRowView(frame: .zero)
        view.onLineChange = { newLine in
            DispatchQueue.main.async { line = newLine }
        }
        view.setActive(active)
        view.apply(snapshot)
        return view
    }
    func updateNSView(_ view: NativeLyricsRowView, context: Context) {
        view.onLineChange = { newLine in
            DispatchQueue.main.async { line = newLine }
        }
        view.setActive(active)
        view.apply(snapshot)
    }
    static func dismantleNSView(_ view: NativeLyricsRowView, coordinator: ()) {
        view.stop()
    }
}
#endif
#endif
