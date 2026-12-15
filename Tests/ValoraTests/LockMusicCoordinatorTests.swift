import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Valora
import ReferenceCore

/// Fully isolated adapter doubles. No NSWindow, NSHostingView, notification
/// center, Space, NSSound or wall-clock wait is created by these tests.
@MainActor
final class LockMusicCoordinatorTests: XCTestCase {
    final class FakeWindow: LockPresentationWindow {
        let size: CGSize
        var ignoresMouseEvents = false
        var frame: CGRect
        var isVisible = false
        var rootView: AnyView?
        var closed = false
        var sharingType: NSWindow.SharingType = .readOnly
        var originWrites = 0
        var windowNumber: Int
        init(size: CGSize, ordinal: Int = 0) {
            windowNumber = 100 + Int(size.width) + 1000 * ordinal
            self.size = size
            frame = CGRect(origin: .zero, size: size)
        }

        func setRootView(_ view: AnyView) { rootView = view }
        func clearRootView() { rootView = nil }
        func setFrameOrigin(_ origin: CGPoint) { originWrites += 1; frame.origin = origin }
        func setSharingType(_ type: NSWindow.SharingType) { sharingType = type }
        func orderFrontRegardless() { isVisible = true }
        func orderOut() { isVisible = false }
        func close() { closed = true }
    }

    final class FakeWindowFactory: LockPresentationWindowFactory {
        var windows: [FakeWindow] = []
        func makeWindow(size: CGSize, level: NSWindow.Level, ignoresMouseEvents: Bool) -> any LockPresentationWindow {
            let window = FakeWindow(size: size, ordinal: windows.filter { $0.size == size }.count)
            window.ignoresMouseEvents = ignoresMouseEvents
            windows.append(window)
            return window
        }
    }

    private actor LyricsProbe: LyricsProviding {
        private(set) var titles: [String] = []
        func lyrics(for request: LyricsRequest) async throws -> LyricsFetchResult {
            titles.append(request.title)
            return .noLyrics
        }
    }

    final class FakeSpace: LockPresentationSpace {
        var attachResult = true
        var deniedWindows = Set<Int>()
        var denyOnce = Set<Int>()
        var migrateResult = true
        /// nil keeps the legacy add-only meaning used by the older regressions.
        var exclusiveResult: [String: Any]?
        var exclusiveResultsByWindow: [Int: [String: Any]] = [:]
        var exclusiveCalls: [Int] = []
        var attached: [Int] = []
        var detached: [Int] = []
        func attachWindowNumber(_ number: Int) -> Bool {
            if denyOnce.remove(number) != nil { return false }
            let accepted = attachResult && !deniedWindows.contains(number)
            if accepted { attached.append(number) }
            return accepted
        }
        func detachWindowNumber(_ number: Int) { detached.append(number) }
        var spaceID: UInt64 = 145
        func diagnostic() -> [AnyHashable: Any] { [:] }
        func windowSpaceIDs(_ number: Int) -> [NSNumber]? { [NSNumber(value: spaceID)] }
        func migrateWindowNumberToOwnedSpace(_ number: Int) -> Bool {
            guard migrateResult else { return false }
            attached.append(number)
            return true
        }
        func migrateWindowNumberExclusively(_ number: Int) -> [String: Any] {
            exclusiveCalls.append(number)
            if let result = exclusiveResultsByWindow[number] { return result }
            if let exclusiveResult { return exclusiveResult }
            return ["ok": migrateWindowNumberToOwnedSpace(number), "reason": "fake-default"]
        }
    }

    final class FakeNotch: LockNotchWindow {
        var windowNumber: Int
        init(_ number: Int) { windowNumber = number }
    }

    final class FakeEventSource: LockSystemEventSource {
        var onLocked: (@MainActor @Sendable (Bool) -> Void)?
        var onSleep: (@MainActor @Sendable () -> Void)?
        var onWake: (@MainActor @Sendable () -> Void)?
        var onScreensChanged: (@MainActor @Sendable () -> Void)?
        var startCount = 0
        var stopCount = 0
        func start() { startCount += 1 }
        func stop() { stopCount += 1 }
        func deliverLocked(_ value: Bool) { onLocked?(value) }
        func deliverSleep() { onSleep?() }
        func deliverWake() { onWake?() }
    }

    final class FakeTask: LockScheduledTask {
        let delay: TimeInterval
        var action: (@MainActor @Sendable () -> Void)?
        var cancelled = false
        var fired = false
        init(delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
            self.delay = delay
            self.action = action
        }
        func cancel() { cancelled = true; action = nil }
        func fire() {
            guard !cancelled, !fired else { return }
            fired = true
            action?()
        }
    }

    final class FakeScheduler: LockScheduling {
        var tasks: [FakeTask] = []
        func schedule(after seconds: TimeInterval,
                      _ action: @escaping @MainActor @Sendable () -> Void) -> any LockScheduledTask {
            let task = FakeTask(delay: seconds, action: action)
            tasks.append(task)
            return task
        }
    }

    final class FakeCollapse {
        var completions: [() -> Void] = []
        func runNext() {
            guard !completions.isEmpty else { return }
            completions.removeFirst()()
        }
        func runAll() {
            while !completions.isEmpty { runNext() }
        }
    }

    final class GeometryAnimatorSpy: NotchRetractionAnimating {
        var commits = 0
        var pending: [(changes: () -> Void, completion: () -> Void)] = []
        func animate(_ changes: @escaping @MainActor () -> Void,
                     completion: @escaping @MainActor () -> Void) {
            commits += 1
            changes()
            pending.append((changes, completion))
        }
        func completeNext() {
            guard !pending.isEmpty else { return }
            pending.removeFirst().completion()
        }
    }

    final class SoundSpy: LockSoundPlaying {
        var lockCount = 0
        var unlockCount = 0
        var stopCount = 0
        func playLock() { lockCount += 1 }
        func playUnlock() { unlockCount += 1 }
        func stop() { stopCount += 1 }
    }

    private var suite = ""
    private var defaults: UserDefaults!
    private var settings: RevivalSettings!
    private var model: AppModel!
    private var factory: FakeWindowFactory!
    private var space: FakeSpace!
    private var events: FakeEventSource!
    private var scheduler: FakeScheduler!
    private var collapse: FakeCollapse!
    private var geometry: GeometryAnimatorSpy!
    private var sound: SoundSpy!
    private var notch: FakeNotch!
    private var notchUpdates: CurrentValueSubject<Int?, Never>!
    private var now: TimeInterval = 0
    private var sessionLocked = false

    override func setUp() async throws {
        try await super.setUp()
        suite = "com.wangqing.valora.lock.isolated.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(["enableLockScreen": true,
                      "allowNowPlayingWidgetWhenLocked": true,
                      "allowConnectivityWidgetWhenLocked": true,
                      "playSoundOnLock": true,
                      "playSoundOnUnlock": true,
                      "showLyrics": true,
                      "lockScreenLyrics": true],
                     forKey: "referenceSettingsUI")
        settings = RevivalSettings(defaults: defaults)
        // The device module's own switch is now the only source for the lock
        // device card, so the fixture starts with that module enabled.
        settings.bluetoothEnabled = true
        model = AppModel(settings: settings)
        model.title = "Fixture"
        model.artist = "Fixture artist"
        model.playing = true
        factory = FakeWindowFactory()
        space = FakeSpace()
        events = FakeEventSource()
        scheduler = FakeScheduler()
        collapse = FakeCollapse()
        geometry = GeometryAnimatorSpy()
        sound = SoundSpy()
        notch = FakeNotch(11)
        notchUpdates = CurrentValueSubject<Int?, Never>(11)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    private func makeCoordinator(useProductionCollapse: Bool = false,
                                 displays: (@MainActor () -> [DisplayDescriptor])? = nil) -> LockMusicCoordinator {
        let frameProvider: (@MainActor () -> CGRect?)?
        if displays == nil { frameProvider = { CGRect(x: 0, y: 0, width: 1728, height: 1117) } }
        else { frameProvider = nil }
        return LockMusicCoordinator(model,
            notchWindowProvider: { [weak self] in self?.notch },
            notchWindowUpdates: notchUpdates.eraseToAnyPublisher(),
            windowFactory: factory,
            overlayWindowFactory: factory,
            overlayFrameProvider: frameProvider,
            displayProvider: displays ?? { LockDisplayPolicy.availableDisplays() },
            spaceFactory: { [weak self] in self?.space },
            eventSource: events,
            scheduler: scheduler,
            collapsePresentation: useProductionCollapse ? nil : { [weak self] completion in
                self?.collapse.completions.append(completion)
            },
            geometryAnimator: geometry,
            clock: { [weak self] in self?.now ?? 0 },
            sessionLocked: { [weak self] in self?.sessionLocked ?? false },
            sound: sound)
    }

    func testUnchangedRefreshDoesNotRepublishGeometryOrRepositionHiddenCards() async {
        let display = DisplayDescriptor(id: "test", name: "Test",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeAreaTop: 32,
            auxiliaryLeftWidth: 600, auxiliaryRightWidth: 600, menuBarHeight: 32,
            isBuiltIn: true)
        let coordinator = makeCoordinator(displays: { [display] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        await drain()
        let writes = factory.windows.map(\.originWrites)
        var geometryPublications = 0
        let token = model.lockScreen.$notchGeometry.dropFirst().sink { _ in geometryPublications += 1 }
        var ownershipChanges = 0
        let ownership = Publishers.Merge(model.lockScreen.$overlayReady.dropFirst(), model.lockScreen.$notchMounted.dropFirst())
            .sink { _ in ownershipChanges += 1 }
        coordinator.refresh()
        coordinator.refresh()
        XCTAssertEqual(ownershipChanges, 0)
        XCTAssertEqual(geometryPublications, 0)
        XCTAssertEqual(factory.windows.map(\.originWrites), writes)
        XCTAssertFalse(coordinator.visible)
        token.cancel()
        ownership.cancel()
    }

    func testStableOverlaySkipsRedundantMovementAndCorrectsDrift() async throws {
        sessionLocked = true
        let display = DisplayDescriptor(id: "main", name: "Main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        let coordinator = makeCoordinator(displays: { [display] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        await drain()
        let overlay = try XCTUnwrap(factory.windows.first { $0.size.width == 624 })
        let origin = overlay.frame.origin
        let writes = overlay.originWrites
        var mountChanges = 0
        let mount = model.lockScreen.$notchMounted.dropFirst().sink { _ in mountChanges += 1 }
        defer { mount.cancel() }
        coordinator.refresh()
        coordinator.refresh()
        XCTAssertEqual(overlay.originWrites, writes)
        XCTAssertEqual(mountChanges, 0)
        overlay.frame.origin.x += 12
        coordinator.refresh()
        XCTAssertEqual(overlay.frame.origin, origin)
        XCTAssertEqual(overlay.originWrites, writes + 1)
        XCTAssertTrue(model.lockScreen.overlayReady)
        XCTAssertTrue(overlay.isVisible)
    }

    func testSingleMetadataBurstRefreshesLockPlacementOnceOnDesktop() async {
        let display = DisplayDescriptor(id: "main", name: "Main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        var reads = 0
        let coordinator = makeCoordinator(displays: { reads += 1; return [display] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        XCTAssertEqual(reads, 1, "initial placement must still be synchronous")
        await drain()
        reads = 0
        model.title = "Next"
        model.artist = "Artist"
        model.album = "Album"
        model.playbackSource.bundleIdentifier = "test.player"
        await drain()
        XCTAssertEqual(reads, 1)
        model.playing = false
        await drain()
        XCTAssertEqual(reads, 2, "a later update must run without a waiting interval")
        notchUpdates.send(notch.windowNumber)
        await drain()
        XCTAssertEqual(reads, 3, "the same window number can carry new screen geometry")
    }

    func testPlacementCorrectsLiveFrameDriftAndRespondsToDisplayChange() async {
        var display = DisplayDescriptor(id: "test", name: "Test",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeAreaTop: 32,
            auxiliaryLeftWidth: 600, auxiliaryRightWidth: 600, menuBarHeight: 32,
            isBuiltIn: true)
        let coordinator = makeCoordinator(displays: { [display] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        await drain()
        let card = factory.windows[0]
        let expected = card.frame.origin
        card.frame.origin.x += 23
        coordinator.refresh()
        XCTAssertEqual(card.frame.origin, expected, "live frame drift must not be hidden by a stale target cache")
        let oldGeometry = model.lockScreen.notchGeometry
        display = DisplayDescriptor(id: "external", name: "External",
            frame: CGRect(x: -1920, y: -100, width: 1920, height: 1080), safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        coordinator.refresh()
        XCTAssertNotEqual(card.frame.origin, expected)
        XCTAssertNotEqual(model.lockScreen.notchGeometry, oldGeometry)
    }

    private func drain() async {
        await Task.yield()
        await Task.yield()
        await Task.yield()
    }

    private func fireDelay(_ delay: TimeInterval) {
        scheduler.tasks.first(where: { $0.delay == delay && !$0.cancelled && !$0.fired })?.fire()
    }

    private func completeLockStages() {
        collapse.runNext()
        fireDelay(0)
        geometry.completeNext()
    }

    func testLockTargetOwnsOverlayMusicAndDeviceFramesAcrossClamshellChange() {
        let builtIn = DisplayDescriptor(id: "internal", name: "Internal",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeAreaTop: 32,
            auxiliaryLeftWidth: 771.5, auxiliaryRightWidth: 771.5,
            menuBarHeight: 32, isBuiltIn: true)
        let external = DisplayDescriptor(id: "external", name: "External",
            frame: CGRect(x: -1920, y: 300, width: 1920, height: 1080), safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 25)
        let screens = CurrentValueSubject<[DisplayDescriptor], Never>([external, builtIn]) // External is main, built-in is preferred.
        settings.forceSimulatedNotch = true
        var preferences = defaults.dictionary(forKey: "referenceSettingsUI") ?? [:]
        preferences["showOnDisplay"] = SettingsDisplayCatalog.key(for: builtIn)
        defaults.set(preferences, forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        let coordinator = makeCoordinator(displays: { screens.value })
        coordinator.setEnabled(true)
        coordinator.setLocked(true)
        completeLockStages()
        let overlay = factory.windows.last!
        XCTAssertEqual(factory.windows.count, 3)
        XCTAssertEqual(overlay.frame.maxY, builtIn.frame.maxY)
        XCTAssertEqual(coordinator.panel.frame.midX, builtIn.frame.midX)
        XCTAssertEqual(coordinator.panel.frame.minY, 190.57, accuracy: 0.001,
                       "built-in window must retain its accepted placement")
        XCTAssertEqual(coordinator.informationPanel.frame.midX, builtIn.frame.midX)
        XCTAssertTrue(model.lockScreen.notchGeometry?.hasPhysicalNotch == true)

        screens.value = [external] // Built-in disappears on lid close.
        events.onScreensChanged?()
        XCTAssertEqual(factory.windows.count, 3, "display changes must reuse one overlay")
        XCTAssertEqual(overlay.frame.maxY, external.frame.maxY)
        XCTAssertEqual(coordinator.panel.frame.midX, external.frame.midX)
        // V0096-R3: user confirmed 30% was too high; the external branch is kept
        // and the reference fraction is back to 21% (300 + 0.21*1080 = 526.8).
        XCTAssertEqual(coordinator.panel.frame.minY, 526.8, accuracy: 0.001,
                       "production placement must pass external policy: minY300 + height1080 * 0.30")
        XCTAssertEqual(coordinator.informationPanel.frame.midX, external.frame.midX)
        XCTAssertFalse(model.lockScreen.notchGeometry?.hasPhysicalNotch == true)
        // On a screen without a physical notch the lock shape follows the
        // existing "force simulated notch" switch.
        XCTAssertEqual(settings.forceSimulatedNotch, true)
        XCTAssertEqual(model.lockScreen.notchGeometry?.compact.height, 24,
                       "simulated lock geometry must use the simulated shape, not the capsule")
        settings.forceSimulatedNotch = false
        events.onScreensChanged?()
        XCTAssertEqual(model.lockScreen.notchGeometry?.compact.height, 19.5,
                       "switch off keeps the capsule shape")
        coordinator.stop()
    }

    func testSharedDisplayMovesOverlayAndCardsBackToReconnectedPreferredDisplay() async throws {
        let internalScreen = DisplayDescriptor(id: "internal", name: "Internal", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            safeAreaTop: 32, auxiliaryLeftWidth: 771, auxiliaryRightWidth: 771, menuBarHeight: 32, isBuiltIn: true)
        let external = DisplayDescriptor(id: "external", name: "External", frame: CGRect(x: -1920, y: 300, width: 1920, height: 1080),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 25)
        let screens = CurrentValueSubject<[DisplayDescriptor], Never>([internalScreen, external])
        let coordinator = makeCoordinator(displays: { screens.value })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        coordinator.setLocked(true)
        completeLockStages()
        let overlay = try XCTUnwrap(factory.windows.last)
        func assertTarget(_ target: DisplayDescriptor, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(overlay.frame.midX, target.frame.midX, file: file, line: line)
            XCTAssertEqual(overlay.frame.maxY, target.frame.maxY, file: file, line: line)
            XCTAssertEqual(coordinator.panel.frame.midX, target.frame.midX, file: file, line: line)
            XCTAssertEqual(coordinator.informationPanel.frame.midX, target.frame.midX, file: file, line: line)
            XCTAssertEqual(model.lockScreen.notchGeometry?.hasPhysicalNotch, target.isBuiltIn, file: file, line: line)
            XCTAssertEqual(factory.windows.count, 3, file: file, line: line)
        }
        assertTarget(internalScreen)
        let draft = SettingsDraft(defaults: defaults)
        let chosen = LockDisplayPolicy.selectionKey(for: external)
        draft.binding(LockMusicPreferences.displayKey, LockMusicPreferences.automaticDisplay).wrappedValue = chosen
        await drain()
        assertTarget(external)
        XCTAssertEqual(settings.selectedDisplay, chosen)
        screens.value = [internalScreen]
        draft.reconcileDisplaySelection(in: screens.value)
        events.onScreensChanged?()
        assertTarget(internalScreen)
        XCTAssertEqual(RevivalSettings(defaults: defaults).lockPreferences.display, chosen)
        screens.value = [external, internalScreen]
        draft.reconcileDisplaySelection(in: screens.value)
        events.onScreensChanged?()
        assertTarget(external)
    }

    func testAllDisplaysSharesPlaybackSessionAndCleansUpEveryWindow() throws {
        func display(_ id: String, x: CGFloat, internalScreen: Bool = false) -> DisplayDescriptor {
            DisplayDescriptor(id: id, name: id, frame: CGRect(x: x, y: 0, width: 1440, height: 900),
                              safeAreaTop: internalScreen ? 32 : 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil,
                              menuBarHeight: 25, isBuiltIn: internalScreen)
        }
        let a = display("internal", x: 0, internalScreen: true)
        let b = display("left", x: -1440)
        let c = display("right", x: 1440)
        let screens = CurrentValueSubject<[DisplayDescriptor], Never>([a, b])
        let draft = SettingsDraft(defaults: defaults)
        draft.binding(LockMusicPreferences.displayKey, "").wrappedValue = "All displays"
        let coordinator = makeCoordinator(displays: { screens.value })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        XCTAssertEqual(factory.windows.count, 2, "unlocked desktop keeps the existing primary pair only")
        coordinator.setLocked(true)
        completeLockStages()
        func visible(_ width: CGFloat) -> [FakeWindow] {
            factory.windows.filter { $0.size.width == width && $0.isVisible && !$0.closed }
        }
        func visibleCenters(_ width: CGFloat) -> Set<CGFloat> { Set(visible(width).map { $0.frame.midX }) }
        XCTAssertEqual(visibleCenters(624), [a.frame.midX, b.frame.midX])
        XCTAssertEqual(visibleCenters(385), [a.frame.midX, b.frame.midX])
        XCTAssertTrue(visible(385).allSatisfy { !$0.ignoresMouseEvents && $0.rootView != nil && space.attached.contains($0.windowNumber) })
        XCTAssertEqual(settings.selectedDisplay, "All displays")
        XCTAssertEqual(sound.lockCount, 1)
        let firstCard = try XCTUnwrap(visible(385).first { $0.frame.midX == a.frame.midX })
        let removedCard = try XCTUnwrap(visible(385).first { $0.frame.midX == b.frame.midX })
        let removedOverlay = try XCTUnwrap(visible(624).first { $0.frame.midX == b.frame.midX })
        fireDelay(0.032)
        XCTAssertTrue(coordinator.appeared)
        screens.value = [a, c]
        events.onScreensChanged?()
        XCTAssertEqual(visibleCenters(385), [a.frame.midX, c.frame.midX])
        XCTAssertEqual(visibleCenters(624), [a.frame.midX, c.frame.midX])
        XCTAssertTrue(firstCard.isVisible && !firstCard.closed)
        XCTAssertTrue(removedCard.closed && removedOverlay.closed)
        XCTAssertNil(removedCard.rootView)
        XCTAssertTrue(space.detached.contains(removedOverlay.windowNumber))
        XCTAssertTrue(coordinator.appeared)
        screens.value = [a, b, c]
        events.onScreensChanged?()
        XCTAssertEqual(visibleCenters(385), Set(screens.value.map { $0.frame.midX }))
        XCTAssertEqual(visibleCenters(624), Set(screens.value.map { $0.frame.midX }))
        coordinator.setLocked(false)
        XCTAssertTrue(visible(385).isEmpty)
        XCTAssertEqual(visible(624).count, 3, "retain the badges through the existing unlock animation")
        fireDelay(0.8)
        geometry.completeNext()
        XCTAssertTrue(visible(624).isEmpty)
        XCTAssertTrue(factory.windows.dropFirst(2).allSatisfy { $0.closed && $0.rootView == nil })
        XCTAssertEqual(sound.unlockCount, 1)
    }

    func testAllDisplaysSurvivesPrimaryCardFailureAndDropsExtraWindowsOnSelectionChange() async throws {
        let main = DisplayDescriptor(id: "main", name: "Main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        let builtIn = DisplayDescriptor(id: "laptop", name: "Laptop", frame: CGRect(x: 1440, y: 200, width: 1728, height: 1117),
            safeAreaTop: 32, auxiliaryLeftWidth: 770, auxiliaryRightWidth: 770, menuBarHeight: 32, isBuiltIn: true)
        let draft = SettingsDraft(defaults: defaults)
        let selection = draft.binding(LockMusicPreferences.displayKey, LockMusicPreferences.automaticDisplay)
        selection.wrappedValue = "All displays"
        let coordinator = makeCoordinator(displays: { [main, builtIn] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        let primary = try XCTUnwrap(factory.windows.first)
        space.deniedWindows = [primary.windowNumber]
        coordinator.setLocked(true)
        completeLockStages()
        fireDelay(0.032)
        XCTAssertFalse(primary.isVisible)
        XCTAssertTrue(coordinator.appeared, "a working second screen can drive the shared card entrance")
        let second = try XCTUnwrap(factory.windows.first { $0.size.width == 385 && $0.frame.midX == builtIn.frame.midX })
        XCTAssertTrue(second.isVisible)
        XCTAssertTrue(model.lockScreen.musicCardVisible, "the visible secondary card still needs playback updates")
        space.deniedWindows.removeAll()
        coordinator.refresh()
        XCTAssertTrue(primary.isVisible)
        selection.wrappedValue = "Built-in display"
        await drain()
        XCTAssertTrue(second.closed)
        XCTAssertTrue(primary.isVisible)
        XCTAssertEqual(primary.frame.midX, builtIn.frame.midX)
        XCTAssertEqual(factory.windows.filter { $0.size.width == 624 && $0.isVisible }.count, 1)
        selection.wrappedValue = "All displays"
        await drain()
        events.onSleep?()
        XCTAssertTrue(factory.windows.filter { $0.size.width == 624 }.allSatisfy { !$0.isVisible })
        events.onWake?()
        XCTAssertEqual(factory.windows.filter { $0.size.width == 624 && $0.isVisible }.count, 2)
        XCTAssertEqual(factory.windows.filter { $0.size.width == 385 && $0.isVisible }.count, 2)
        coordinator.stop()
        XCTAssertTrue(factory.windows.allSatisfy { $0.closed && !$0.isVisible && $0.rootView == nil })
    }

    func testPanelBoundsUseInjectedWindowFactory() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        // The lock card lives in a small transparent panel; the card itself is
        // 345pt wide inside the 385pt host. The host is exactly the tallest
        // visible card, never a taller invisible click-catching region.
        XCTAssertEqual(coordinator.panel.frame.size,
                       CGSize(width: 385, height: LockMusicCoordinator.canvasHeight))
        XCTAssertEqual(coordinator.informationPanel.frame.size, CGSize(width: 360, height: 94))
        XCTAssertEqual(factory.windows.count, 2)
        coordinator.stop()
    }

    func testSoundEdgesUseSpyAndInitialLockedBaselineDoesNotPlay() {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        XCTAssertEqual(sound.lockCount, 0, "startup locked state establishes baseline only")
        events.deliverLocked(false)
        XCTAssertEqual(sound.unlockCount, 1)
        events.deliverLocked(false)
        XCTAssertEqual(sound.unlockCount, 1, "same-state event must not replay")
        events.deliverLocked(true)
        XCTAssertEqual(sound.lockCount, 1)
        coordinator.stop()
    }

    func testDefaultLockSoundIsOffAndUnlockStaysOn() {
        defaults.set(["enableLockScreen": true,
                      "allowNowPlayingWidgetWhenLocked": true,
                      "allowConnectivityWidgetWhenLocked": true,
                      "playSoundOnLock": false,
                      "playSoundOnUnlock": true], forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        XCTAssertEqual(sound.lockCount, 0)
        events.deliverLocked(false)
        XCTAssertEqual(sound.unlockCount, 1)
        coordinator.stop()
    }

    func testDisableStopsPresentationAndRestoresNormalMusicState() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        XCTAssertTrue(model.lockScreen.isSessionLocked)
        coordinator.setEnabled(false)
        XCTAssertFalse(coordinator.enabled)
        XCTAssertFalse(model.lockScreen.isSessionLocked)
        XCTAssertFalse(model.showsLockActivity)
        XCTAssertTrue(factory.windows.allSatisfy(\.closed))
        XCTAssertGreaterThanOrEqual(sound.stopCount, 1)
        coordinator.stop()
    }

    func testStopStartRebuildsPausedDeadlineAndSleepState() async {
        sessionLocked = true
        model.playing = false
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        let firstDeadline = scheduler.tasks.filter { $0.delay == 600 }
        XCTAssertEqual(firstDeadline.count, 1, "paused locked start must schedule one 600s deadline")

        // Emulate a deadline that has already expired, then reuse the same
        // coordinator via the AppDelegate setEnabled path.
        now = 600
        scheduler.tasks.filter { $0.delay == 600 }.first?.fire()
        XCTAssertFalse(coordinator.visible)
        coordinator.setEnabled(false)
        now = 900
        coordinator.setEnabled(true)
        await drain()
        let secondDeadline = scheduler.tasks.filter { $0.delay == 600 }
        XCTAssertEqual(secondDeadline.count, 2, "same input after restart must establish a fresh deadline")
        XCTAssertTrue(secondDeadline.last?.fired == false)

        // Sleeping state must not survive stop/start.
        events.deliverSleep()
        XCTAssertFalse(coordinator.visible)
        coordinator.setEnabled(false)
        now = 901
        coordinator.setEnabled(true)
        await drain()
        XCTAssertTrue(coordinator.visible, "new session must not inherit the old sleeping state")
        coordinator.stop()
    }

    func testIndependentCompactMusicDoesNotSkipCollapseOnRealPresenterPath() {
        let coordinator = makeCoordinator(useProductionCollapse: true)
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        XCTAssertFalse(model.expanded)
        XCTAssertTrue(model.showsMusicActivity)
        XCTAssertGreaterThan(model.visibleSize.width, model.notchGeometry.compact.width)
        events.deliverLocked(true)
        XCTAssertEqual(model.lockScreen.indicator.phase, .locking,
                       "compact music has side wings too: the production collapsed-player shortcut must not immediately commit the lock badge before those wings retract")
        XCTAssertFalse(model.showsLockActivity)
    }

    func testCompactProductionCollapsePathUsesNeutralBaseBeforeBadge() {
        let coordinator = makeCoordinator(useProductionCollapse: true)
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        XCTAssertFalse(model.expanded)
        XCTAssertGreaterThan(model.visibleSize.width, model.notchGeometry.compact.width)
        events.deliverLocked(true)
        XCTAssertEqual(model.lockScreen.indicator.phase, .locking)
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .neutralizing)
        XCTAssertEqual(model.visibleSize, model.notchGeometry.compact)
        XCTAssertFalse(model.showsMusicActivity)
        XCTAssertFalse(model.showsLockActivity)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        XCTAssertTrue(model.showsLockActivity)
    }

    func testIndependentUnlockRetractsBadgeBeforeRestoringMusicGeometry() {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        events.deliverLocked(false)
        XCTAssertEqual(model.lockScreen.indicator.phase, .unlocking)
        scheduler.tasks.first(where: { $0.delay == 0.8 && !$0.cancelled })?.fire()
        XCTAssertEqual(model.lockScreen.indicator.phase, .restoring)
        XCTAssertFalse(model.showsMusicActivity,
                       "after open-lock glyph, a distinct neutral collapse must precede restoring music; directly showing music only crossfades content")
        XCTAssertEqual(model.visibleSize, model.notchGeometry.compact,
                       "the unlock collapse stage must use the neutral notch size before expanding music again")
    }

    func testLockWaitsForBoundedNormalCollapseBeforeShowingBadge() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        let topBefore = model.contour.topInset
        events.deliverLocked(true)
        XCTAssertEqual(model.lockScreen.indicator.phase, .locking)
        XCTAssertTrue(model.lockScreen.isSessionLocked)
        XCTAssertTrue(model.isLockTransitioning)
        XCTAssertTrue(model.showsMusicActivity, "normal music remains mounted while it collapses")
        XCTAssertFalse(model.showsLockActivity, "the badge must not appear before the collapse completion")
        XCTAssertEqual(collapse.completions.count, 1)
        XCTAssertEqual(model.contour.topInset, topBefore, "transition must stay top-anchored")
        collapse.runNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locking,
                       "the compact production completion must not jump directly to the badge")
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .neutralizing)
        XCTAssertTrue(model.isLockNeutralGeometry)
        XCTAssertFalse(model.showsMusicActivity)
        XCTAssertFalse(model.showsLockActivity)
        XCTAssertEqual(model.visibleSize, model.notchGeometry.compact,
                       "neutral stage must retract compact music side wings before badge expansion")
        model.showsOutputVolume = true
        model.connection.toast = AudioDevice(id: "toast", name: "AirPods", left: 70, right: 70,
                                             single: nil, active: true, isAirPods: true,
                                             modelUID: "2013 4c")
        model.isPointerInside = true
        XCTAssertEqual(model.visibleSize, model.notchGeometry.compact,
                       "neutral geometry must suppress output height, toast width and peek")
        XCTAssertEqual(model.hoverScale, CGSize(width: 1, height: 1),
                       "neutral geometry must suppress hover deformation")
        XCTAssertEqual(model.contour.topInset, topBefore)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        XCTAssertTrue(model.lockScreen.isSessionLocked)
        XCTAssertTrue(model.showsLockActivity)
        XCTAssertFalse(model.showsMusicActivity)
        XCTAssertEqual(model.contour.topInset, topBefore)
        coordinator.stop()
    }

    func testUnlockShowsOpenGlyphThenRestoresNormalMusicBeforeBadgeHidden() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        completeLockStages()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        let musicNumber = coordinator.panel.windowNumber
        events.deliverLocked(false)
        XCTAssertEqual(model.lockScreen.indicator.phase, .unlocking)
        XCTAssertTrue(model.lockScreen.isSessionLocked, "normal music waits for the open-glyph stage")
        XCTAssertFalse(coordinator.visible, "lock-only music card is removed at unlock start")
        XCTAssertTrue(space.detached.contains(musicNumber), "music panel detach is immediate")
        let unlockTask = scheduler.tasks.first(where: { $0.delay == 0.8 && !$0.cancelled })
        unlockTask?.fire()
        XCTAssertEqual(model.lockScreen.indicator.phase, .restoring)
        XCTAssertTrue(model.lockScreen.isSessionLocked, "session stays locked while the badge retracts")
        XCTAssertFalse(model.showsMusicActivity,
                       "music must not return until the neutral base stage completes")
        XCTAssertEqual(model.visibleSize, model.notchGeometry.compact)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden)
        XCTAssertFalse(model.lockScreen.isSessionLocked)
        XCTAssertTrue(model.showsMusicActivity, "latest music restores after the neutral stage")
        XCTAssertGreaterThan(model.visibleSize.width, model.notchGeometry.compact.width)
        coordinator.stop()
    }

    func testSleepCancelsQueuedNeutralStage() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        collapse.runNext()
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .neutralizing)
        events.deliverSleep()
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden,
                       "a neutral completion queued before sleep must not resurrect the lock stage")
        events.deliverWake()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        coordinator.stop()
    }

    func testRapidLockUnlockRejectsStaleLockCompletion() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        XCTAssertEqual(model.lockScreen.indicator.phase, .locking)
        events.deliverLocked(false)
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden)
        XCTAssertFalse(model.lockScreen.isSessionLocked)
        collapse.runAll()
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden, "old collapse completion must not resurrect the badge")
        events.deliverLocked(true)
        XCTAssertEqual(model.lockScreen.indicator.phase, .locking)
        completeLockStages()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        coordinator.stop()
    }

    func testOldEventCallbacksAreRejectedAcrossStopStartAndNewOnesWork() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        let oldLock = events.onLocked
        let oldSleep = events.onSleep
        coordinator.setEnabled(false)
        coordinator.setEnabled(true)
        await drain()
        oldLock?(false)
        oldLock?(true)
        oldSleep?()
        XCTAssertEqual(sound.lockCount, 0)
        XCTAssertEqual(sound.unlockCount, 0)
        XCTAssertTrue(model.lockScreen.isSessionLocked)
        XCTAssertTrue(coordinator.visible, "old sleep/unlock callbacks must not poison the new session")

        events.deliverLocked(false)
        XCTAssertTrue(model.lockScreen.isSessionLocked, "unlock glyph stage keeps normal content out")
        XCTAssertEqual(sound.unlockCount, 1, "valid new event must still work")
        XCTAssertFalse(coordinator.visible)
        scheduler.tasks.first(where: { $0.delay == 0.8 && !$0.cancelled && !$0.fired })?.fire()
        XCTAssertTrue(model.lockScreen.isSessionLocked, "neutral retract stage keeps the session locked")
        XCTAssertEqual(model.lockScreen.indicator.phase, .restoring)
        geometry.completeNext()
        XCTAssertFalse(model.lockScreen.isSessionLocked, "restore completion releases the normal music surface")
        coordinator.stop()
    }

    func testBatteryAndPlayerWindowsReceiveOnlyTheirOwnUpdates() async {
        sessionLocked = true
        let display = DisplayDescriptor(id: "fixture", name: "Fixture", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            safeAreaTop: 32, auxiliaryLeftWidth: 600, auxiliaryRightWidth: 600, menuBarHeight: 32, isBuiltIn: true)
        let coordinator = makeCoordinator(displays: { [display] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        await drain()
        var battery = 0
        var card = 0
        let a = coordinator.informationUpdates.objectWillChange.sink { battery += 1 }
        let b = coordinator.cardUpdates.objectWillChange.sink { card += 1 }
        defer { a.cancel(); b.cancel() }
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods", left: 70, right: 75,
                                     single: nil, active: true, isAirPods: true, modelUID: "2013 4c")]
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.battery, 70)
        XCTAssertEqual(battery, 1)
        XCTAssertEqual(card, 0)
        coordinator.showsVolume.toggle()
        XCTAssertEqual(battery, 1)
        XCTAssertEqual(card, 1)
        model.connection.devices[0].left = 30
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.battery, 30)
        XCTAssertEqual(battery, 2)
        XCTAssertEqual(card, 1)
    }

    func testInformationPublishesNilDeviceBatteryAndOffTransitions() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        var values: [AudioDevice?] = []
        let token = coordinator.$informationAirPods.sink { values.append($0) }
        defer { token.cancel() }
        await drain()
        XCTAssertEqual(coordinator.informationAirPods, nil)

        var device = AudioDevice(id: "fixture", name: "AirPods", left: 70, right: 75,
                                 single: nil, active: true, isAirPods: true, modelUID: "2013 4c")
        model.connection.devices = [device]
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.id, "fixture")
        XCTAssertEqual(coordinator.informationAirPods?.battery, 70)

        device.left = 40; device.right = 45
        model.connection.devices = [device]
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.battery, 40, "same ID battery change must publish")

        device.modelUID = "2014 4c"
        model.connection.devices = [device]
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.modelUID, "2014 4c",
                       "same ID model change must publish")

        model.connection.devices = []
        await drain()
        XCTAssertNil(coordinator.informationAirPods)

        model.connection.devices = [device]
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.id, "fixture")
        settings.bluetoothEnabled = false
        await drain()
        XCTAssertNil(coordinator.informationAirPods,
                     "device module off must clear the cached card immediately")
        settings.bluetoothEnabled = true
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.id, "fixture",
                       "re-enabling the device module restores the card")
        coordinator.stop()
    }

    /// An archived lock-only preference must no longer veto the module switch.
    func testArchivedLockOnlyPreferencesNoLongerGateTheCards() async {
        defaults.set(["enableLockScreen": true,
                      "allowNowPlayingWidgetWhenLocked": false,
                      "allowConnectivityWidgetWhenLocked": false], forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        sessionLocked = true
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods", left: 60, right: 61,
                                     single: nil, active: true, isAirPods: true, modelUID: "2013 4c")]
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        XCTAssertTrue(coordinator.visible,
                      "Now Playing on must still show the lock card despite the stale lock-only false")
        XCTAssertEqual(coordinator.informationAirPods?.id, "fixture",
                       "device module on still shows the device card")
        coordinator.stop()
    }

    func testTurningOffNowPlayingHidesOnlyTheLockMusicCard() async {
        sessionLocked = true
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods", left: 60, right: 61,
                                     single: nil, active: true, isAirPods: true, modelUID: "2013 4c")]
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        XCTAssertTrue(coordinator.visible)
        model.settings.nowPlayingEnabled = false
        await drain()
        XCTAssertFalse(coordinator.visible, "music module off hides the lock music card")
        XCTAssertEqual(coordinator.informationAirPods?.id, "fixture",
                       "the device card follows its own module, not the music switch")
        coordinator.refresh()
        coordinator.refresh()
        XCTAssertFalse(coordinator.visible, "off keeps the lock music card hidden")
        coordinator.stop()
    }

    func testLockLyricsToggleRepositionsPanelAndKeepsBottomAligned() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        fireDelay(0.032)
        let withLyricsTop = coordinator.panel.frame.minY
        defaults.set(["showLyrics": true, "lockScreenLyrics": false],
                     forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        await drain()
        let withoutLyricsTop = coordinator.panel.frame.minY
        XCTAssertEqual(withoutLyricsTop - withLyricsTop,
                       -LockCardLayout.lyricBlock, accuracy: 0.001)
        defaults.set(["showLyrics": true, "lockScreenLyrics": true],
                     forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        await drain()
        XCTAssertEqual(coordinator.panel.frame.minY, withLyricsTop, accuracy: 0.001)
        coordinator.stop()
    }

    func testLockLyricsActiveIsIndependentAndEndsAfterExit() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        fireDelay(0.032)
        XCTAssertTrue(coordinator.visible)
        XCTAssertTrue(coordinator.lyricsActive,
                      "the lock lyric row is active while the card is presented")
        model.notchSurfaceOnScreen = false
        await drain()
        XCTAssertTrue(coordinator.lyricsActive,
                      "desktop notch visibility must not control the lock lyric clock")
        model.settings.nowPlayingEnabled = false
        await drain()
        XCTAssertFalse(coordinator.visible)
        XCTAssertFalse(model.lockScreen.musicCardVisible, "fetching stops at the beginning of the exit")
        XCTAssertTrue(coordinator.lyricsActive,
                      "the row stays alive through the card exit animation")
        fireDelay(0.85)
        XCTAssertFalse(coordinator.lyricsActive,
                       "the lyric clock/session is released only after the card exits")
        coordinator.stop()
    }

    func testBeginUnlockClearsLockLyricsActive() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        fireDelay(0.032)
        XCTAssertTrue(coordinator.lyricsActive)
        events.deliverLocked(false)
        await drain()
        XCTAssertFalse(coordinator.lyricsActive,
                       "the direct beginUnlock orderOut path must clear the row clock")
        coordinator.stop()
    }

    func testStopClearsLockLyricsActiveImmediately() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        fireDelay(0.032)
        XCTAssertTrue(coordinator.lyricsActive)
        coordinator.stop()
        XCTAssertFalse(coordinator.lyricsActive)
    }

    func testInformationDeviceToNilAndGlobalOff() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        let device = AudioDevice(id: "fixture", name: "AirPods", left: nil, right: nil,
                                 single: nil, active: true, isAirPods: true, modelUID: "2013 4c")
        model.connection.devices = [device]
        await drain()
        XCTAssertEqual(coordinator.informationAirPods?.id, "fixture")
        XCTAssertNil(coordinator.informationAirPods?.battery)
        model.connection.devices = []
        await drain()
        XCTAssertNil(coordinator.informationAirPods)
        model.connection.devices = [device]
        await drain()
        defaults.set(["enableLockScreen": false], forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        await drain()
        XCTAssertNil(coordinator.informationAirPods)
        coordinator.stop()
    }

    func testNowPlayingGlobalSwitchHidesAndRestoresWithoutMediaSnapshot() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        XCTAssertTrue(coordinator.visible)
        model.settings.nowPlayingEnabled = false
        await drain()
        XCTAssertFalse(coordinator.visible)
        XCTAssertTrue(model.lockScreen.isSessionLocked, "lock indicator remains independent")
        model.settings.nowPlayingEnabled = true
        await drain()
        XCTAssertTrue(coordinator.visible, "restoring global music reopens the lock card")
        coordinator.stop()
    }

    func testLockedMetadataBurstRetainsRecoveryAfterTransientAttachmentFailure() async {
        sessionLocked = true
        settings.nowPlayingEnabled = false
        let display = DisplayDescriptor(id: "main", name: "Main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        let coordinator = makeCoordinator(displays: { [display] })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        await drain()
        XCTAssertFalse(coordinator.panel.isVisible)
        space.denyOnce.insert(coordinator.panel.windowNumber)
        settings.nowPlayingEnabled = true
        model.title = "Replacement"
        await drain()
        XCTAssertTrue(space.denyOnce.isEmpty)
        XCTAssertTrue(coordinator.panel.isVisible, "the next notification must retry the hidden card")
        XCTAssertTrue(model.lockScreen.musicCardVisible)
        fireDelay(0.032)
        XCTAssertTrue(coordinator.appeared)
        XCTAssertTrue(coordinator.lyricsActive)
    }

    func testRealLockUsesOverlayInsteadOfPrimaryNotchWindow() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertTrue(model.lockScreen.overlayReady)
        XCTAssertTrue(space.attached.contains(724), "the dedicated lock overlay is attached")
        notch = FakeNotch(22)
        notchUpdates.send(22)
        await drain()
        XCTAssertTrue(model.lockScreen.overlayReady)
        XCTAssertFalse(space.attached.contains(22), "primary notch is not attached while overlay owns the surface")
        coordinator.stop()
        XCTAssertTrue(space.detached.contains(724))
    }

    func testIndependentUnlockDetachesMusicAndInformationWindows() async {
        sessionLocked = true
        model.connection.devices = [AudioDevice(id: "fixture", name: "AirPods", left: 70, right: 75,
                                    single: nil, active: true, isAirPods: true, modelUID: "2013 4c")]
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        await drain()
        let musicNumber = coordinator.panel.windowNumber
        let informationNumber = coordinator.informationPanel.windowNumber
        XCTAssertTrue(space.attached.contains(musicNumber))
        XCTAssertTrue(space.attached.contains(informationNumber))
        events.deliverLocked(false)
        await drain()
        XCTAssertFalse(coordinator.panel.isVisible)
        XCTAssertTrue(space.detached.contains(musicNumber), "unlock must remove the music window from the owned lock Space, not merely order it out")
        XCTAssertTrue(space.detached.contains(informationNumber))
        XCTAssertTrue(model.lockScreen.overlayReady, "the dedicated overlay stays mounted for its unlocking animation")
        scheduler.tasks.first(where: { $0.delay == 0.8 && !$0.cancelled && !$0.fired })?.fire()
        XCTAssertTrue(model.lockScreen.overlayReady,
                      "neutral animation still owns the lock overlay after the open glyph")
        geometry.completeNext()
        XCTAssertTrue(space.detached.contains(724), "neutral completion releases the lock overlay")
    }

    func testIndependentNeutralGeometryRetainsNotchSpaceOwnership() {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        XCTAssertTrue(model.lockScreen.overlayReady)
        events.deliverLocked(false)
        fireDelay(0.8)
        XCTAssertEqual(model.lockScreen.indicator.phase, .restoring)
        XCTAssertTrue(model.lockScreen.isSessionLocked)
        XCTAssertTrue(model.lockScreen.overlayReady,
                      "neutral geometry still animates in the dedicated lock overlay")
        XCTAssertFalse(space.detached.contains(724),
                       "detach only after the neutral collapse/restore boundary finishes")
        geometry.completeNext()
        XCTAssertFalse(model.lockScreen.overlayReady)
    }

    func testIndependentLockNeutralAttachesBeforeShowingBadge() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        events.deliverLocked(true)
        collapse.runNext()
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .neutralizing)
        XCTAssertTrue(model.lockScreen.isSessionLocked)
        XCTAssertTrue(model.lockScreen.overlayReady,
                      "the compact-collapse stage must own the dedicated lock overlay before its badge appears")
    }

    func testNeutralCompletionIsOneShotAndOldCallbackCannotRelock() {
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        collapse.runNext()
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .neutralizing)
        XCTAssertEqual(geometry.pending.count, 1)
        // Unlock before the neutral animation completes; the pending callback
        // must not resurrect a badge on a later dispatch.
        events.deliverLocked(false)
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .hidden)
        XCTAssertFalse(model.lockScreen.isSessionLocked)
        // A fresh lock creates a fresh completion; completing it once advances
        // exactly once, and a second completion has no pending target.
        events.deliverLocked(true)
        collapse.runNext()
        fireDelay(0)
        XCTAssertEqual(model.lockScreen.indicator.phase, .neutralizing)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        geometry.completeNext()
        XCTAssertEqual(model.lockScreen.indicator.phase, .locked)
        coordinator.stop()
    }

    func testSpaceFailureFailsClosed() async {
        space.attachResult = false
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertFalse(model.lockScreen.notchMounted)
        XCTAssertFalse(coordinator.panel.isVisible)
        XCTAssertFalse(model.lockScreen.musicCardVisible)
        coordinator.stop()
    }

    func testMusicAttachmentFailureDefersLyricsUntilTheCardIsOrdered() async {
        sessionLocked = true
        space.attachResult = false
        model.notchSurfaceOnScreen = false
        let display = DisplayDescriptor(id: "main", name: "Main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        let coordinator = makeCoordinator(displays: { [display] })
        var demand: [Bool] = []
        let changes = model.lockScreen.$musicCardVisible.dropFirst().sink { demand.append($0) }
        defer { changes.cancel(); coordinator.stop() }
        coordinator.setEnabled(true)
        fireDelay(0.032)
        XCTAssertFalse(coordinator.panel.isVisible)
        XCTAssertFalse(coordinator.appeared)
        XCTAssertTrue(demand.isEmpty)

        let provider = LyricsProbe()
        let lyrics = LyricsController(model: model, provider: provider)
        lyrics.start()
        defer { lyrics.cancel() }
        XCTAssertFalse(lyrics.verificationTaskIsActive)
        model.title = "Replacement"
        lyrics.mediaMetadataChanged()
        coordinator.refresh()
        XCTAssertEqual(model.lyrics.status, .idle)
        XCTAssertFalse(lyrics.verificationTaskIsActive)
        let hiddenTitles = await provider.titles
        XCTAssertTrue(hiddenTitles.isEmpty)

        let completed = XCTestExpectation(description: "Recovered card requested the current track")
        let result = model.$lyrics.first { $0.status == .noLyrics }.sink { _ in completed.fulfill() }
        defer { result.cancel() }
        space.attachResult = true
        coordinator.refresh()
        XCTAssertTrue(coordinator.panel.isVisible)
        XCTAssertFalse(coordinator.appeared)
        fireDelay(0.032)
        XCTAssertTrue(coordinator.appeared)
        let wait = await XCTWaiter.fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(wait, .completed)
        let titles = await provider.titles
        XCTAssertEqual(titles, ["Replacement"])
        XCTAssertEqual(demand, [true])
    }

    func testCardDemandFollowsLastDisplayWithoutReplayingEntrance() {
        sessionLocked = true
        let display = DisplayDescriptor(id: "main", name: "Main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaTop: 0, auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        let screens = CurrentValueSubject<[DisplayDescriptor], Never>([display])
        let coordinator = makeCoordinator(displays: { screens.value })
        coordinator.setEnabled(true)
        defer { coordinator.stop() }
        fireDelay(0.032)
        XCTAssertTrue(model.lockScreen.musicCardVisible)
        XCTAssertTrue(coordinator.lyricsActive)

        screens.value = []
        events.onScreensChanged?()
        XCTAssertFalse(coordinator.panel.isVisible)
        XCTAssertFalse(model.lockScreen.musicCardVisible)
        XCTAssertFalse(coordinator.lyricsActive)

        screens.value = [display]
        events.onScreensChanged?()
        XCTAssertTrue(coordinator.panel.isVisible)
        XCTAssertTrue(model.lockScreen.musicCardVisible)
        XCTAssertTrue(coordinator.lyricsActive)
        XCTAssertTrue(coordinator.appeared)
        XCTAssertEqual(scheduler.tasks.filter { $0.delay == 0.032 }.count, 1)
        events.deliverLocked(false)
        XCTAssertFalse(model.lockScreen.musicCardVisible)
    }

    func testOverlayFailureKeepsPrimaryFallbackVisible() async {
        space.migrateResult = false
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertFalse(model.lockScreen.overlayReady)
        XCTAssertTrue(model.lockScreen.notchMounted, "primary remains the known fallback when overlay migration fails")
        XCTAssertTrue(space.attached.contains(11))
        coordinator.stop()
    }

    func testIndependentOverlayFailureDoesNotRecreateOnOrdinaryRefresh() async {
        space.migrateResult = false
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        let preparedCount = factory.windows.count
        coordinator.refresh()
        coordinator.refresh()
        XCTAssertEqual(factory.windows.count, preparedCount,
            "fallback must stay stable instead of allocating/closing a new window on each media refresh")
        XCTAssertFalse(model.lockScreen.overlayReady)
        XCTAssertTrue(model.lockScreen.notchMounted)
        coordinator.stop()
    }

    func testNotchMountPrefersOwnedSpaceOnlyAndSkipsAddOnly() async {
        space.exclusiveResult = ["ok": true, "reason": "captured"]
        // Keep the dedicated overlay out of the way so the primary mount path is
        // the one under test.
        space.exclusiveResultsByWindow = [724: ["ok": false, "reason": "not-exclusive"]]
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertTrue(space.exclusiveCalls.contains(11),
                      "the primary notch is moved into the owned Space only")
        XCTAssertFalse(space.attached.contains(11),
                       "the ordinary desktop membership is not re-added, so the panel cannot ride the lock zoom")
        XCTAssertTrue(model.lockScreen.notchMounted)
        coordinator.stop()
    }

    func testNotchMountFallsBackToAddOnlyWhenExclusiveIsRefused() async {
        space.exclusiveResult = ["ok": false, "reason": "not-exclusive"]
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertTrue(space.exclusiveCalls.contains(11))
        XCTAssertTrue(space.attached.contains(11),
                      "the known-visible add-only membership remains the fallback")
        XCTAssertTrue(model.lockScreen.notchMounted)
        coordinator.stop()
    }

    func testOverlayUsesExclusiveMigrationAndReportsRealBranch() async {
        space.exclusiveResult = ["ok": false, "reason": "membership-not-exclusive"]
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertFalse(model.lockScreen.overlayReady)
        XCTAssertTrue(space.exclusiveCalls.contains(724),
                      "the overlay attempts the owned-Space-only mount, including empty membership")
        XCTAssertTrue(model.lockScreen.notchMounted, "primary stays visible when the overlay is refused")
        coordinator.stop()
    }

    func testMasterSwitchToggledWhileLockedHidesAndRestores() async {
        sessionLocked = true
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertTrue(model.lockScreen.overlayReady || model.lockScreen.notchMounted)
        let panelBeforeStop = coordinator.panel
        coordinator.setEnabled(false)
        await drain()
        XCTAssertFalse(coordinator.enabled)
        XCTAssertFalse(panelBeforeStop?.isVisible ?? false)
        XCTAssertFalse(model.lockScreen.overlayReady)
        XCTAssertFalse(model.lockScreen.notchMounted)
        XCTAssertTrue(space.detached.contains(724),
                      "the isolated lock surface is released when the master switch goes off")
        coordinator.setEnabled(true)
        events.deliverLocked(true)
        await drain()
        XCTAssertTrue(coordinator.visible)
        coordinator.stop()
    }

    func testUnrelatedPreferenceChangeDoesNotResetDeadlineGeneration() async {
        sessionLocked = true
        model.playing = false
        let coordinator = makeCoordinator()
        coordinator.setEnabled(true)
        await drain()
        let deadlineBefore = scheduler.tasks.filter { $0.delay == 600 }.count
        defaults.set(["enableLockScreen": true,
                      "allowNowPlayingWidgetWhenLocked": true,
                      "allowConnectivityWidgetWhenLocked": false,
                      "playSoundOnLock": false,
                      "playSoundOnUnlock": false,
                      "hoverDelay": 0.5], forKey: "referenceSettingsUI")
        settings.reloadPreferences()
        await drain()
        XCTAssertEqual(scheduler.tasks.filter { $0.delay == 600 }.count, deadlineBefore,
                       "unrelated settings must not create a fresh deadline")
        coordinator.stop()
    }
}
