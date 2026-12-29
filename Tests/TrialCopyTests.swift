import XCTest
@testable import Seal

/// A copy to try (scripts/trial.sh) sits beside the installed Seal, and what
/// keeps its meetings apart is the folder it opens.
final class TrialCopyTests: XCTestCase {

    func testACopyKeepsItsLibraryUnderItsOwnName() {
        XCTAssertEqual(DemoMode.trialFolder(named: "Seal Import"), "Seal Import")
        XCTAssertEqual(DemoMode.trialFolder(named: " Seal Simple\n"), "Seal Simple")
    }

    func testNoNameLeadsToTheRealLibraryOrAnotherAppsFolder() {
        for name in [nil, "", " ", "Seal", "Seal ", "seal", "SEAL", "Notes", "../Seal", "Seal /../Seal", "Seal Import/../Seal"] {
            XCTAssertEqual(DemoMode.trialFolder(named: name), "Seal Simple", name ?? "none")
        }
    }
}
