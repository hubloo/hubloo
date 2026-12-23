import Foundation

/// ToolInput reads the JSON input of a tool call or of a permission request. A malformed input
/// reads as empty: the screens then show less, never fail.
public struct ToolInput: Sendable {
    private let values: [String: JSONValue]

    /// The input of the given JSON text.
    public init(_ json: String) {
        let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        values = object?.compactMapValues(JSONValue.init) ?? [:]
    }

    init(values: [String: JSONValue]) {
        self.values = values
    }

    /// The text of key, nil when absent or not a text.
    public func string(_ key: String) -> String? {
        if case .string(let value) = values[key] { return value }
        return nil
    }

    /// The boolean of key, nil when absent or not a boolean.
    public func bool(_ key: String) -> Bool? {
        if case .bool(let value) = values[key] { return value }
        return nil
    }

    /// The number of key, nil when absent or not a number.
    public func number(_ key: String) -> Double? {
        if case .number(let value) = values[key] { return value }
        return nil
    }

    /// The first text among keys, in their order.
    public func string(anyOf keys: [String]) -> String? {
        keys.lazy.compactMap { string($0) }.first
    }

    /// The objects of the list key.
    public func objects(_ key: String) -> [ToolInput] {
        guard case .array(let items) = values[key] else { return [] }
        return items.compactMap { item in
            if case .object(let values) = item { return ToolInput(values: values) }
            return nil
        }
    }

    /// The texts of the list key, nil when it is no list or holds anything else.
    public func strings(_ key: String) -> [String]? {
        guard case .array(let items) = values[key] else { return nil }
        var texts: [String] = []
        for item in items {
            guard case .string(let text) = item else { return nil }
            texts.append(text)
        }
        return texts
    }

    /// The object under key.
    public func object(_ key: String) -> ToolInput? {
        if case .object(let values) = values[key] { return ToolInput(values: values) }
        return nil
    }
}

/// A JSON value kept apart from Foundation's untyped objects, so it crosses threads.
enum JSONValue: Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])

    init?(_ any: Any) {
        switch any {
        case let value as String: self = .string(value)
        case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): self = .bool(value.boolValue)
        case let value as NSNumber: self = .number(value.doubleValue)
        case let value as [Any]: self = .array(value.compactMap(JSONValue.init))
        case let value as [String: Any]: self = .object(value.compactMapValues(JSONValue.init))
        default: return nil
        }
    }
}
