import Foundation
import Testing
@testable import LaunchdKit

/// Create a scratch directory, run the body against it, then clean up.
private func withTempDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "PlistCatalogTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    return try body(dir)
}

private let echoXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>Label</key>
        <string>com.example.echo</string>
        <key>ProgramArguments</key>
        <array>
            <string>/bin/echo</string>
            <string>hello</string>
        </array>
        <key>RunAtLoad</key>
        <true/>
    </dict>
    </plist>
    """

/// One of every scan scenario: XML, binary, corrupt, no Label, uppercase
/// extension, a non-plist file, and a subdirectory named like a plist.
private func populateFixtures(in dir: URL) throws {
    try Data(echoXML.utf8).write(to: dir.appending(path: "com.example.echo.plist"))

    let binaryJob: [String: Any] = [
        "Label": "com.example.binary",
        "ProgramArguments": ["/usr/bin/true"],
        "RunAtLoad": false,
    ]
    let binaryData = try PropertyListSerialization.data(
        fromPropertyList: binaryJob, format: .binary, options: 0)
    try binaryData.write(to: dir.appending(path: "binary-job.plist"))

    try Data("<?xml version=\"1.0\"?><plist><dict>".utf8)
        .write(to: dir.appending(path: "broken.plist"))

    let noLabelXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>ProgramArguments</key>
            <array><string>/usr/bin/true</string></array>
        </dict>
        </plist>
        """
    try Data(noLabelXML.utf8).write(to: dir.appending(path: "stemfallback.plist"))

    try Data("just some notes".utf8).write(to: dir.appending(path: "notes.txt"))

    let nested = dir.appending(path: "Nested.plist", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data(echoXML.utf8).write(to: nested.appending(path: "inner.plist"))

    let upperXML = echoXML.replacingOccurrences(of: "com.example.echo", with: "com.example.upper")
    try Data(upperXML.utf8).write(to: dir.appending(path: "UPPER.PLIST"))
}

@Test func scanFindsOnlyPlistFilesSortedByLabel() throws {
    try withTempDirectory { dir in
        try populateFixtures(in: dir)
        let results = PlistCatalog.scanDirectory(dir, source: .userAgents)
        #expect(results.map(\.label) == [
            "broken", "com.example.binary", "com.example.echo",
            "com.example.upper", "stemfallback",
        ])
        #expect(results.allSatisfy { $0.source == .userAgents })
    }
}

@Test func xmlPlistDecodes() throws {
    try withTempDirectory { dir in
        try populateFixtures(in: dir)
        let results = PlistCatalog.scanDirectory(dir, source: .globalAgents)
        let echo = try #require(results.first { $0.label == "com.example.echo" })
        #expect(echo.loadError == nil)
        #expect(echo.programArguments == ["/bin/echo", "hello"])
        #expect(echo.program == "/bin/echo")
        #expect(echo.runAtLoad)
        #expect(echo.content?["RunAtLoad"] == .boolean(true))
    }
}

@Test func binaryPlistDecodes() throws {
    try withTempDirectory { dir in
        try populateFixtures(in: dir)
        let results = PlistCatalog.scanDirectory(dir, source: .globalDaemons)
        let binary = try #require(results.first { $0.label == "com.example.binary" })
        #expect(binary.loadError == nil)
        #expect(binary.programArguments == ["/usr/bin/true"])
        #expect(!binary.runAtLoad)
        #expect(binary.content?["RunAtLoad"] == .boolean(false))
    }
}

@Test func corruptFileStaysVisibleWithLoadError() throws {
    try withTempDirectory { dir in
        try populateFixtures(in: dir)
        let results = PlistCatalog.scanDirectory(dir, source: .userAgents)
        let broken = try #require(results.first { $0.label == "broken" })
        #expect(broken.content == nil)
        #expect(broken.loadError != nil)
    }
}

@Test func missingLabelFallsBackToFilenameStem() throws {
    try withTempDirectory { dir in
        try populateFixtures(in: dir)
        let results = PlistCatalog.scanDirectory(dir, source: .userAgents)
        let fallback = try #require(results.first { $0.label == "stemfallback" })
        #expect(fallback.loadError == nil)
        #expect(fallback.content != nil)
        #expect(fallback.programArguments == ["/usr/bin/true"])
    }
}

@Test func missingDirectoryReturnsEmpty() throws {
    let bogus = FileManager.default.temporaryDirectory
        .appending(path: "PlistCatalogTests-missing-\(UUID().uuidString)")
    #expect(PlistCatalog.scanDirectory(bogus, source: .userAgents).isEmpty)

    // A home without Library/LaunchAgents, via the public entry point.
    try withTempDirectory { home in
        #expect(PlistCatalog.scan(.userAgents, home: home).isEmpty)
    }
}

@Test func appleDaemonsLiveSmokeScan() {
    let results = PlistCatalog.scan(.appleDaemons, home: FileManager.default.homeDirectoryForCurrentUser)
    #expect(results.count > 50)
    #expect(results.allSatisfy { !$0.label.isEmpty })
}

@Test func bridgingDistinguishesScalarNumericTypes() throws {
    let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>Flag</key><true/>
            <key>Count</key><integer>1</integer>
            <key>Ratio</key><real>1.5</real>
        </dict>
        </plist>
        """
    let object = try PropertyListSerialization.propertyList(
        from: Data(xml.utf8), options: [], format: nil)
    let value = try #require(PlistValue(bridging: object))
    guard case .dictionary(let entries) = value else {
        Issue.record("expected a dictionary root")
        return
    }
    #expect(entries["Flag"] == .boolean(true))
    #expect(entries["Flag"] != .integer(1))
    #expect(entries["Count"] == .integer(1))
    #expect(entries["Ratio"] == .real(1.5))
    #expect(entries["Ratio"] != .integer(1))
}
