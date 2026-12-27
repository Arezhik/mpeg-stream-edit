import XCTest
import PlayerBridge

final class CaptionControlTests: XCTestCase {
    private let suiteName = "mpeg-stream-edit.CaptionControlTests"

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaultShowCaptionsMapsToSubVisibilityYes() {
        XCTAssertTrue(CaptionControl.defaultShowCaptions)
        XCTAssertEqual(CaptionControl.subVisibility(showCaptions: true), "yes")
        XCTAssertEqual(CaptionControl.accessibilityValue(showCaptions: true), "on")
    }

    func testHiddenCaptionsMapToSubVisibilityNo() {
        XCTAssertEqual(CaptionControl.subVisibility(showCaptions: false), "no")
        XCTAssertEqual(CaptionControl.accessibilityValue(showCaptions: false), "off")
    }

    func testToggleEnabledOnlyWhenFileOpenAndCaptionsPresent() {
        XCTAssertFalse(CaptionControl.toggleEnabled(fileOpen: false, captionsPresent: false))
        XCTAssertFalse(CaptionControl.toggleEnabled(fileOpen: false, captionsPresent: true))
        XCTAssertFalse(CaptionControl.toggleEnabled(fileOpen: true, captionsPresent: false))
        XCTAssertTrue(CaptionControl.toggleEnabled(fileOpen: true, captionsPresent: true))
    }

    func testHelpTextWhenDisabledAndEnabled() {
        XCTAssertEqual(CaptionControl.help(enabled: false), "No closed captions in this file")
        XCTAssertEqual(CaptionControl.help(enabled: true), "Show Closed Captions (⌥⌘C)")
    }

    func testControlCopy() {
        XCTAssertEqual(CaptionControl.defaultsKey, "showClosedCaptions")
        XCTAssertEqual(CaptionControl.symbolName, "captions.bubble")
        XCTAssertEqual(CaptionControl.editStripAccessibilityIdentifier, "mpegStreamEdit.editStrip.captions")
        XCTAssertEqual(CaptionControl.accessibilityLabel, "Show Closed Captions")
        XCTAssertEqual(CaptionControl.menuTitle, "Show Closed Captions")
        XCTAssertEqual(CaptionControl.settingsTitle, "Show closed captions")
        XCTAssertTrue(CaptionControl.highlightsCaptionControl(showCaptions: true, enabled: true))
        XCTAssertFalse(CaptionControl.highlightsCaptionControl(showCaptions: true, enabled: false))
        XCTAssertFalse(CaptionControl.highlightsCaptionControl(showCaptions: false, enabled: true))
    }

    func testProbeHintFromSubtitleOrEIA608() {
        XCTAssertTrue(CaptionControl.probeHintsCaptions([
            (codecType: "subtitle", codecName: "mov_text"),
        ]))
        XCTAssertTrue(CaptionControl.probeHintsCaptions([
            (codecType: "video", codecName: "mpeg2video"),
            (codecType: "video", codecName: "eia_608"),
        ]))
        XCTAssertTrue(CaptionControl.probeHintsCaptions([
            (codecType: "subtitle", codecName: nil),
        ]))
        XCTAssertFalse(CaptionControl.probeHintsCaptions([]))
        XCTAssertFalse(CaptionControl.probeHintsCaptions([
            (codecType: "video", codecName: "mpeg2video"),
            (codecType: "audio", codecName: "ac3"),
        ]))
    }

    func testTrackListSubMeansCaptions() {
        XCTAssertTrue(CaptionControl.trackListHasCaptions(["video", "audio", "sub"]))
        XCTAssertFalse(CaptionControl.trackListHasCaptions(["video", "audio"]))
        XCTAssertFalse(CaptionControl.trackListHasCaptions([]))
    }

    func testCaptionsPresentUsesProbeUntilTrackList() {
        XCTAssertFalse(CaptionControl.captionsArePresent(
            fileOpen: false,
            probeHint: true,
            trackListKnown: true,
            trackHasSubtitle: true
        ))
        XCTAssertFalse(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: nil,
            trackListKnown: false,
            trackHasSubtitle: false
        ))
        XCTAssertFalse(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: false,
            trackListKnown: false,
            trackHasSubtitle: false
        ))
        XCTAssertTrue(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: true,
            trackListKnown: false,
            trackHasSubtitle: false
        ))
        XCTAssertTrue(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: false,
            trackListKnown: true,
            trackHasSubtitle: true
        ))
        // A list with no sub track is not a final absent. The probe hint still applies.
        XCTAssertTrue(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: true,
            trackListKnown: true,
            trackHasSubtitle: false
        ))
        XCTAssertFalse(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: false,
            trackListKnown: true,
            trackHasSubtitle: false
        ))
        XCTAssertFalse(CaptionControl.captionsArePresent(
            fileOpen: true,
            probeHint: nil,
            trackListKnown: true,
            trackHasSubtitle: false
        ))
    }

    func testTrackListWithoutSubStaysUnknownUntilSubAppearsAndThenSticks() {
        XCTAssertNil(CaptionControl.presenceAfterTrackRead(previous: nil, types: nil))
        XCTAssertNil(CaptionControl.presenceAfterTrackRead(
            previous: nil,
            types: ["video", "audio"]
        ))
        XCTAssertNil(CaptionControl.presenceAfterTrackRead(previous: nil, types: []))
        let seen = CaptionControl.presenceAfterTrackRead(
            previous: nil,
            types: ["video", "audio", "sub"]
        )
        XCTAssertEqual(seen, true)
        XCTAssertEqual(
            CaptionControl.presenceAfterTrackRead(previous: seen, types: ["video", "audio"]),
            true
        )
        XCTAssertEqual(CaptionControl.presenceAfterTrackRead(previous: true, types: nil), true)
    }

    func testPreferenceMissingKeyDefaultsOnAndSavedFalseIsReadBack() {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("expected an in-memory UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        XCTAssertNil(defaults.object(forKey: CaptionControl.defaultsKey))
        XCTAssertTrue(CaptionControl.loadShowCaptions(from: defaults))
        CaptionControl.saveShowCaptions(false, to: defaults)
        XCTAssertFalse(CaptionControl.loadShowCaptions(from: defaults))
        CaptionControl.saveShowCaptions(true, to: defaults)
        XCTAssertTrue(CaptionControl.loadShowCaptions(from: defaults))
    }
}
