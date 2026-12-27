import Foundation

/// Saved closed-caption visibility and the rules the strip, View menu, and Settings share.
///
/// mpv `sub-visibility` follows `showCaptions`. `sid` stays on auto.
/// A probe hint can show the toggle before `track-list` shows a `sub` track.
/// A list with no `sub` track stays unknown. Once a `sub` track is seen, presence sticks for that load.
public enum CaptionControl {
    public static let defaultsKey = "showClosedCaptions"
    public static let defaultShowCaptions = true
    public static let symbolName = "captions.bubble"
    public static let editStripAccessibilityIdentifier = "mpegStreamEdit.editStrip.captions"
    public static let accessibilityLabel = "Show Closed Captions"
    public static let menuTitle = "Show Closed Captions"
    public static let settingsTitle = "Show closed captions"

    public static func subVisibility(showCaptions: Bool) -> String {
        showCaptions ? "yes" : "no"
    }

    public static func toggleEnabled(fileOpen: Bool, captionsPresent: Bool) -> Bool {
        fileOpen && captionsPresent
    }

    public static func help(enabled: Bool) -> String {
        enabled ? "Show Closed Captions (⌥⌘C)" : "No closed captions in this file"
    }

    public static func accessibilityValue(showCaptions: Bool) -> String {
        showCaptions ? "on" : "off"
    }

    /// Highlight only while the control is on and the user can change it.
    public static func highlightsCaptionControl(showCaptions: Bool, enabled: Bool) -> Bool {
        showCaptions && enabled
    }

    /// ffprobe hint. `codecType` `subtitle` or `codecName` `eia_608`. An empty list is not a hint.
    public static func probeHintsCaptions(_ streams: [(codecType: String, codecName: String?)]) -> Bool {
        streams.contains { stream in
            stream.codecType == "subtitle" || stream.codecName == "eia_608"
        }
    }

    /// mpv `track-list` types. A `sub` track means captions are present.
    public static func trackListHasCaptions(_ types: [String]) -> Bool {
        types.contains("sub")
    }

    /// A seen subtitle track wins. Until then a positive probe hint is enough.
    /// A track list with no `sub` track does not settle absence, so `trackListKnown`
    /// without `trackHasSubtitle` leaves the probe hint in charge.
    /// No file, an unknown list, or a negative hint leaves the toggle off.
    /// The saved preference is still applied to mpv while presence is unknown.
    public static func captionsArePresent(
        fileOpen: Bool,
        probeHint: Bool?,
        trackListKnown: Bool,
        trackHasSubtitle: Bool
    ) -> Bool {
        guard fileOpen else { return false }
        if trackHasSubtitle { return true }
        // An early read with no subtitle is not a final absent answer.
        if trackListKnown { return probeHint == true }
        return probeHint == true
    }

    /// One `track-list` read for this load.
    /// Unreadable types (`nil`) and a list with no `sub` track stay unknown.
    /// A `sub` track returns true and stays true for later reads on this load.
    public static func presenceAfterTrackRead(previous: Bool?, types: [String]?) -> Bool? {
        if previous == true { return true }
        guard let types else { return nil }
        return trackListHasCaptions(types) ? true : nil
    }

    /// Missing key stays on. A stored false is false.
    public static func loadShowCaptions(from defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultShowCaptions }
        return defaults.bool(forKey: defaultsKey)
    }

    public static func saveShowCaptions(_ show: Bool, to defaults: UserDefaults) {
        defaults.set(show, forKey: defaultsKey)
    }
}
