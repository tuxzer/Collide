import XCTest
@testable import CollideCore

final class LayoutTests: XCTestCase {
    let screen = Rect(x: 0, y: 25, width: 1000, height: 600)

    func testHalvesKeepGapAndEdge() {
        let f = LayoutMath.frames(for: LayoutLibrary.halves, in: screen, gap: 10, edge: 8)
        XCTAssertEqual(f.count, 2)
        XCTAssertEqual(f[0].minX, 8)
        XCTAssertEqual(f[0].minY, 33)
        XCTAssertEqual(f[1].maxX, 992)
        XCTAssertEqual(f[1].minX - f[0].maxX, 10, accuracy: 1e-9)
        XCTAssertEqual(f[0].height, 584)
    }

    func testPresetsNeverOverlap() {
        for p in LayoutLibrary.builtIn + LayoutLibrary.starterCustom {
            let f = LayoutMath.frames(for: p, in: screen, gap: 12, edge: 8)
            for i in f.indices { for j in f.indices where j > i {
                XCTAssertFalse(f[i].intersects(f[j]), "\(p.id) cells \(i) and \(j) overlap")
            } }
        }
    }

    func testSuggestionsPreferFavourite() {
        let all = CollideSettings().allLayouts
        XCTAssertEqual(LayoutSuggester.suggestions(for: 4, from: all).first?.id, "half3")
        XCTAssertEqual(LayoutSuggester.suggestions(for: 2, from: all).first?.id, "halves")
        XCTAssertEqual(LayoutSuggester.suggestions(for: 3, from: all).first?.id, "halfstack")
        XCTAssertEqual(LayoutSuggester.suggestions(for: 1, from: all).map(\.id), ["centre", "max"])
        XCTAssertTrue(LayoutSuggester.suggestions(for: 0, from: all).isEmpty)
    }

    func testSuggestionsFallBackToLargestThatFits() {
        let s = LayoutSuggester.suggestions(for: 6, from: CollideSettings().allLayouts)
        XCTAssertFalse(s.isEmpty)
        XCTAssertTrue(s.allSatisfy { $0.windowCount == 4 })
    }

    func testSingleWindowLayoutsAreLastResortForManyWindows() {
        let singles = [LayoutLibrary.maximised, LayoutLibrary.centred]
        XCTAssertTrue(LayoutSuggester.suggestions(for: 3, from: singles + [LayoutLibrary.halves]).allSatisfy { $0.windowCount == 2 })
        XCTAssertEqual(LayoutSuggester.suggestions(for: 3, from: singles).count, 2)
    }

    func testHiddenLayoutsAreNotSuggested() {
        let s = LayoutSuggester.suggestions(for: 4, from: CollideSettings().allLayouts, excluding: ["half3"])
        XCTAssertFalse(s.contains { $0.id == "half3" })
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTripAndMissingKeys() throws {
        var s = CollideSettings()
        s.gap = 20
        s.setRule(.collide, bundleID: "com.apple.Safari", name: "Safari")
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(CollideSettings.self, from: data), s)

        let partial = try JSONDecoder().decode(CollideSettings.self, from: Data(#"{"gap": 4}"#.utf8))
        XCTAssertEqual(partial.gap, 4)
        XCTAssertEqual(partial.edgePadding, CollideSettings().edgePadding)
    }

    func testGhostRulesFromAppRules() {
        var s = CollideSettings()
        s.setRule(.collide, bundleID: "a", name: "A")
        s.setRule(.ignore, bundleID: "b", name: "B")
        let r = s.ghostRules
        XCTAssertTrue(r.alwaysManageBundleIDs.contains("a"))
        XCTAssertTrue(r.alwaysGhostBundleIDs.contains("b"))
        XCTAssertTrue(r.alwaysGhostBundleIDs.contains("com.apple.calculator"))
        XCTAssertEqual(r.minManagedSize, Size(width: 360, height: 220))
    }
}
