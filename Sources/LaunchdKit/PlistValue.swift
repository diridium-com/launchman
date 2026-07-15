import Foundation

/// A property-list value tree. Mirrors what PropertyListSerialization can
/// produce, but Hashable and Sendable so it can flow through Swift 6
/// concurrency and SwiftUI diffing.
public indirect enum PlistValue: Hashable, Sendable {
    case string(String)
    case integer(Int)
    case real(Double)
    case boolean(Bool)
    case date(Date)
    case data(Data)
    case array([PlistValue])
    case dictionary([String: PlistValue])

    /// Convert from a PropertyListSerialization object tree. Returns nil for
    /// values that are not valid plist types.
    public init?(bridging object: Any) {
        switch object {
        case let number as NSNumber:
            // NSNumber bridges bools, integers, and doubles; CFBoolean must
            // be distinguished from a real 0/1 number.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .boolean(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .real(number.doubleValue)
            } else {
                self = .integer(number.intValue)
            }
        case let string as String:
            self = .string(string)
        case let date as Date:
            self = .date(date)
        case let data as Data:
            self = .data(data)
        case let array as [Any]:
            var items: [PlistValue] = []
            items.reserveCapacity(array.count)
            for element in array {
                guard let value = PlistValue(bridging: element) else { return nil }
                items.append(value)
            }
            self = .array(items)
        case let dict as [String: Any]:
            var entries: [String: PlistValue] = [:]
            entries.reserveCapacity(dict.count)
            for (key, element) in dict {
                guard let value = PlistValue(bridging: element) else { return nil }
                entries[key] = value
            }
            self = .dictionary(entries)
        default:
            return nil
        }
    }

    public var typeName: String {
        switch self {
        case .string: "String"
        case .integer: "Integer"
        case .real: "Real"
        case .boolean: "Boolean"
        case .date: "Date"
        case .data: "Data"
        case .array(let items): "Array (\(items.count))"
        case .dictionary(let entries): "Dictionary (\(entries.count))"
        }
    }

    /// A one-line rendering for leaf display. Containers summarize.
    public var displayString: String {
        switch self {
        case .string(let s): s
        case .integer(let i): String(i)
        case .real(let d): String(d)
        case .boolean(let b): b ? "true" : "false"
        case .date(let d): d.formatted(.iso8601)
        case .data(let d): "\(d.count) bytes"
        case .array(let items): "\(items.count) items"
        case .dictionary(let entries): "\(entries.count) keys"
        }
    }
}
