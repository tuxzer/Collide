import XCTest
@testable import CollideCore

final class GhostClassifierTests: XCTestCase {
    let c = GhostClassifier()

    func traits(subrole: String? = "AXStandardWindow", w: Double = 1200, h: Double = 800,
                resizable: Bool = true, modal: Bool = false, fs: Bool = true, min: Bool = true,
                bundle: String? = "com.example.editor", role: String? = "AXWindow") -> WindowTraits {
        WindowTraits(role: role, subrole: subrole, size: Size(width: w, height: h), isResizable: resizable,
                     isModal: modal, hasFullScreenButton: fs, hasMinimizeButton: min, bundleID: bundle)
    }

    func testNormalWindowIsManaged() {
        XCTAssertEqual(c.classify(traits()), .managed)
    }

    func testDialogsAndPanelsAreGhosts() {
        for sub in ["AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXUnknown"] {
            XCTAssertEqual(c.classify(traits(subrole: sub)), .ghost(.nonStandardSubrole), sub)
        }
        XCTAssertEqual(c.classify(traits(subrole: nil)), .ghost(.nonStandardSubrole))
    }

    func testNonWindowRoleIsGhost() {
        XCTAssertEqual(c.classify(traits(role: "AXSheet")), .ghost(.notAWindow))
    }

    func testModalIsGhost() {
        XCTAssertEqual(c.classify(traits(modal: true)), .ghost(.modal))
    }

    func testFixedSizeSettingsWindowIsGhost() {
        XCTAssertEqual(c.classify(traits(w: 700, h: 500, resizable: false)), .ghost(.fixedSize))
    }

    func testUtilityPanelWithoutButtonsIsGhost() {
        XCTAssertEqual(c.classify(traits(fs: false, min: false)), .ghost(.fixedSize))
    }

    func testTinyWindowIsGhost() {
        XCTAssertEqual(c.classify(traits(w: 300, h: 150)), .ghost(.tooSmall))
        // Narrow but tall (e.g. a chat sidebar) stays managed.
        XCTAssertEqual(c.classify(traits(w: 300, h: 900)), .managed)
    }

    func testPerAppRules() {
        XCTAssertEqual(c.classify(traits(bundle: "com.apple.systempreferences")), .ghost(.userRule))
        var rules = GhostRules()
        rules.alwaysManageBundleIDs = ["com.example.fixed"]
        let c2 = GhostClassifier(rules: rules)
        XCTAssertEqual(c2.classify(traits(resizable: false, bundle: "com.example.fixed")), .managed)
        // Even a forced app can't promote a dialog.
        XCTAssertEqual(c2.classify(traits(subrole: "AXDialog", bundle: "com.example.fixed")),
                       .ghost(.nonStandardSubrole))
    }
}
