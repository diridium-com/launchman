import Foundation
import Testing

enum FixtureError: Error {
    case missing(String)
}

/// Load a captured launchctl output fixture by base name (without extension).
func fixture(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures") else {
        throw FixtureError.missing(name)
    }
    return try String(contentsOf: url, encoding: .utf8)
}

@Test func allFixturesArePresent() throws {
    for name in ["list", "print-system", "print-gui", "print-user",
                 "print-disabled-system", "print-disabled-gui",
                 "print-svc-gui-finder", "print-svc-gui-notrunning",
                 "print-svc-system-notfound"] {
        let text = try fixture(name)
        #expect(!text.isEmpty, "fixture \(name) should not be empty")
    }
}
