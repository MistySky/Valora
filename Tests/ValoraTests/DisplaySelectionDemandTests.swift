import XCTest
@testable import Valora

final class DisplaySelectionDemandTests: XCTestCase {
    private func display(_ id: String, name: String = "Studio Display", builtIn: Bool = false,
                         active: Bool = true) -> DisplayDescriptor {
        DisplayDescriptor(id: id, name: name, frame: .zero, safeAreaTop: 0,
                          auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24,
                          isBuiltIn: builtIn, isActive: active)
    }

    // Indices identify the original screens even when names or display IDs match.
    private func assertSelection(_ selection: String, in displays: [DisplayDescriptor],
                                 equals expected: [Int], line: UInt = #line) {
        let screens = Array(displays.indices)
        var reads: [Int] = []
        let selected = SettingsDisplayCatalog.selectedScreens(selection, in: screens) { index in
            reads.append(index)
            return displays[index]
        }
        XCTAssertEqual(reads, screens, line: line)
        XCTAssertEqual(selected, expected, line: line)
    }

    func testLegacyChoicesAndDistinctKeysForSameNamedDisplays() {
        let screens = [display("left"), display("internal", name: "Laptop", builtIn: true), display("right")]
        assertSelection("Main display", in: screens, equals: [0])
        assertSelection("Studio Display", in: screens, equals: [0])
        assertSelection("display:right", in: screens, equals: [2])
        assertSelection("Built-in display", in: screens, equals: [1])
        assertSelection("All displays", in: screens, equals: [1])
    }

    func testEachRefreshResolvesCurrentActivityAndScreenOrder() {
        let laptop = display("internal", name: "Laptop", builtIn: true)
        let external = display("desk")
        let offline = display("desk", active: false)
        assertSelection("display:desk", in: [external, laptop], equals: [0])
        assertSelection("display:desk", in: [offline, laptop], equals: [1])
        assertSelection("display:desk", in: [display("other")], equals: [0])
        assertSelection("display:desk", in: [offline], equals: [])
        assertSelection("display:desk", in: [], equals: [])
        assertSelection("display:desk", in: [laptop, external], equals: [1])
    }

    func testFilteringRetainsEveryMatchingScreenInOriginalOrder() {
        let screens = [display("desk"), display("other"), display("desk")]
        assertSelection("display:desk", in: screens, equals: [0, 2])
    }
}
