import Foundation

/// Discovery and decoding of launchd job definition files on disk.
public enum PlistCatalog {

    /// Scan one standard plist location. A missing or unreadable directory
    /// yields [] (~/Library/LaunchAgents often does not exist).
    public static func scan(_ source: PlistSource, home: URL) -> [ServicePlist] {
        scanDirectory(source.directoryURL(home: home), source: source)
    }

    /// Scan every standard plist location.
    public static func scanAll(home: URL) -> [ServicePlist] {
        PlistSource.allCases.flatMap { scan($0, home: home) }
    }

    /// Non-recursive scan of one directory for *.plist files. Internal so
    /// tests can point it at a fixture directory instead of the fixed
    /// system paths.
    static func scanDirectory(_ url: URL, source: PlistSource) -> [ServicePlist] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        return entries
            .filter { entry in
                entry.pathExtension.lowercased() == "plist"
                    && (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
            }
            .map { read($0, source: source) }
            .sorted { $0.label < $1.label }
    }

    /// Decode one plist file. Failures still produce a ServicePlist carrying
    /// a loadError so unreadable files stay visible instead of vanishing.
    private static func read(_ url: URL, source: PlistSource) -> ServicePlist {
        let stem = url.deletingPathExtension().lastPathComponent

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return ServicePlist(url: url, source: source, label: stem,
                                loadError: "Unreadable file: \(error.localizedDescription)")
        }

        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            return ServicePlist(url: url, source: source, label: stem,
                                loadError: "Not a valid property list: \(error.localizedDescription)")
        }

        guard case .dictionary(let content)? = PlistValue(bridging: object) else {
            return ServicePlist(url: url, source: source, label: stem,
                                loadError: "Property list root is not a dictionary")
        }

        if case .string(let label)? = content["Label"] {
            return ServicePlist(url: url, source: source, label: label, content: content)
        }
        return ServicePlist(url: url, source: source, label: stem, content: content)
    }
}
