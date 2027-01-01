import XCTest
import PlayerBridge

final class PreserveGOPsControlTests: XCTestCase {
    private let suiteName = "mpeg-stream-edit.PreserveGOPsControlTests"

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testPreferenceDefaultsOffAndSavedValueIsRestored() {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("expected an in-memory UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)

        XCTAssertFalse(PreserveGOPsControl.defaultPreserveGOPs)
        XCTAssertNil(defaults.object(forKey: PreserveGOPsControl.defaultsKey))
        XCTAssertFalse(PreserveGOPsControl.loadPreserveGOPs(from: defaults))

        PreserveGOPsControl.savePreserveGOPs(true, to: defaults)
        XCTAssertTrue(PreserveGOPsControl.loadPreserveGOPs(from: defaults))
    }

    func testSettingsCopy() {
        XCTAssertEqual(PreserveGOPsControl.defaultsKey, "preserveGOPsAtInOut")
        XCTAssertEqual(PreserveGOPsControl.settingsTitle, "Preserve GOPs at In/Out")
        XCTAssertEqual(PreserveGOPsControl.menuTitle, "Preserve GOPs at In/Out")
    }
}
