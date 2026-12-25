import Foundation
import XCTest
@testable import PlayerBridge

final class MPVLibraryTests: XCTestCase {
    private let frameworks = URL(fileURLWithPath: "/Bundle/Contents/Frameworks", isDirectory: true)
    private let resources = URL(fileURLWithPath: "/Bundle/Contents/Resources", isDirectory: true)

    private var frameworksLib: String {
        frameworks.appendingPathComponent("libmpv.2.dylib").path
    }

    private var resourcesLib: String {
        resources.appendingPathComponent("libmpv.2.dylib").path
    }

    private var resourcesBinLib: String {
        resources.appendingPathComponent("bin").appendingPathComponent("libmpv.2.dylib").path
    }

    private var homebrewLib: String {
        URL(fileURLWithPath: "/opt/homebrew/lib", isDirectory: true)
            .appendingPathComponent("libmpv.2.dylib").path
    }

    private var usrLocalLib: String {
        URL(fileURLWithPath: "/usr/local/lib", isDirectory: true)
            .appendingPathComponent("libmpv.2.dylib").path
    }

    private func locate(_ existing: Set<String>) -> String {
        MPVLibrary.path(
            frameworksDirectory: frameworks,
            resourceDirectory: resources,
            exists: { existing.contains($0) }
        )
    }

    func testFrameworksPrecedeResourcesAndHomebrew() {
        let existing: Set<String> = [
            frameworksLib,
            resourcesLib,
            resourcesBinLib,
            homebrewLib,
            usrLocalLib,
        ]
        XCTAssertEqual(locate(existing), frameworksLib)
    }

    func testFallsBackToResources() {
        XCTAssertEqual(
            locate([resourcesLib, resourcesBinLib, homebrewLib, usrLocalLib]),
            resourcesLib
        )
    }

    func testFallsBackToResourcesBin() {
        XCTAssertEqual(
            locate([resourcesBinLib, homebrewLib, usrLocalLib]),
            resourcesBinLib
        )
    }

    func testFallsBackToHomebrew() {
        XCTAssertEqual(locate([homebrewLib, usrLocalLib]), homebrewLib)
    }

    func testFallsBackToUsrLocal() {
        XCTAssertEqual(locate([usrLocalLib]), usrLocalLib)
    }

    func testFallsBackToBareName() {
        XCTAssertEqual(locate([]), "libmpv.2.dylib")
    }

    func testNilBundleDirectoriesUseSearchPaths() {
        let found = MPVLibrary.path(
            frameworksDirectory: nil,
            resourceDirectory: nil,
            exists: { $0 == homebrewLib }
        )
        XCTAssertEqual(found, homebrewLib)
    }
}
