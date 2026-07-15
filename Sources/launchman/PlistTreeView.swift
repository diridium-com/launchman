import SwiftUI
import LaunchdKit

/// Disclosure tree over a parsed plist. Keys are sorted; leaves render their
/// value, containers render a type summary.
struct PlistTreeView: View {
    let content: [String: PlistValue]

    var body: some View {
        OutlineGroup(PlistNode.nodes(of: content, parent: "plist"), children: \.children) { node in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(node.key)
                Spacer(minLength: 12)
                Text(node.summary)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(3)
            }
        }
    }
}

private struct PlistNode: Identifiable {
    let id: String
    let key: String
    let value: PlistValue

    static func nodes(of entries: [String: PlistValue], parent: String) -> [PlistNode] {
        entries.keys.sorted().map { key in
            PlistNode(id: "\(parent).\(key)", key: key, value: entries[key]!)
        }
    }

    var children: [PlistNode]? {
        switch value {
        case .dictionary(let entries):
            entries.isEmpty ? nil : Self.nodes(of: entries, parent: id)
        case .array(let items):
            items.isEmpty ? nil : items.enumerated().map { offset, element in
                PlistNode(id: "\(id)[\(offset)]", key: "Item \(offset)", value: element)
            }
        case .string, .integer, .real, .boolean, .date, .data:
            nil
        }
    }

    var summary: String {
        switch value {
        case .array, .dictionary: value.typeName
        default: value.displayString
        }
    }
}
