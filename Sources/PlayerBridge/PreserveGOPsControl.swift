import Foundation

public enum PreserveGOPsControl {
    public static let defaultsKey = "preserveGOPsAtInOut"
    public static let defaultPreserveGOPs = false
    public static let settingsTitle = "Preserve GOPs at In/Out"
    public static let menuTitle = "Preserve GOPs at In/Out"

    public static func loadPreserveGOPs(from defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultPreserveGOPs }
        return defaults.bool(forKey: defaultsKey)
    }

    public static func savePreserveGOPs(_ preserve: Bool, to defaults: UserDefaults) {
        defaults.set(preserve, forKey: defaultsKey)
    }
}
