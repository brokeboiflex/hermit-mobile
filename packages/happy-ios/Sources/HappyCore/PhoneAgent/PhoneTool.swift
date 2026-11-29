import Foundation
import HappyWire

/// Something an agent on this phone can do. Every tool runs inside the
/// app: it has no shell and no process to start, and reaches only what
/// its own type says it reaches.
///
/// A new tool conforms to this and is added in `PhoneAgentTools.make`.
public protocol PhoneTool: Sendable {
    /// The name the model calls it by.
    var name: String { get }
    /// What the model is told it does.
    var summary: String { get }
    /// The JSON Schema of its arguments.
    var parameters: JSONValue { get }
    /// Whether it changes something (a file, a server, a computer's work):
    /// a `read_only` message's turn is not offered it.
    var changesThings: Bool { get }
    /// Runs it. Throwing a `PhoneToolFailure` tells the model what went
    /// wrong in its words; cancelling the task stops it.
    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput
}

/// What a call came to: the text the model reads, and how the transcript
/// draws the call (the daemon's `presentation`), where one of its typed
/// renderings says what the call did.
public struct PhoneToolOutput: Equatable, Sendable {
    public var text: String
    public var presentation: JSONValue?

    public init(text: String, presentation: JSONValue? = nil) {
        self.text = text
        self.presentation = presentation
    }
}

/// A tool's own refusal or failure, in words for the model and the person.
public struct PhoneToolFailure: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

extension PhoneTool {
    var modelDescription: ModelToolDescription {
        ModelToolDescription(name: name, description: summary, parameters: parameters)
    }
}

/// Reading a tool's arguments, each wrong one refused in words.
struct ToolArguments {
    let value: JSONValue

    init(_ value: JSONValue) { self.value = value }

    func string(_ key: String) throws -> String {
        guard let text = value[key]?.stringValue else { throw PhoneToolFailure("Missing required string argument `\(key)`.") }
        return text
    }

    func optionalString(_ key: String) throws -> String? {
        guard let field = value[key], field != .null else { return nil }
        guard let text = field.stringValue else { throw PhoneToolFailure("Argument `\(key)` must be a string.") }
        return text
    }

    func optionalInt(_ key: String) throws -> Int? {
        guard let field = value[key], field != .null else { return nil }
        guard let number = field.numberValue.flatMap(Int.init(exactly:)) else { throw PhoneToolFailure("Argument `\(key)` must be a whole number.") }
        return number
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let field = value[key], field != .null else { return nil }
        guard let flag = field.boolValue else { throw PhoneToolFailure("Argument `\(key)` must be true or false.") }
        return flag
    }
}

/// A JSON Schema for an object of named properties.
enum ToolSchema {
    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map(JSONValue.string)),
            "additionalProperties": .bool(false),
        ])
    }

    static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    static func integer(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    static func boolean(_ description: String) -> JSONValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }
}

/// Text cut to what a model should be handed back, saying so when cut.
enum ToolOutputText {
    static func bounded(_ text: String, limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var cut = String(decoding: text.utf8.prefix(limit), as: UTF8.self)
        // A scalar split by the cut decodes as U+FFFD; it goes.
        while cut.unicodeScalars.last == "\u{FFFD}" { cut.unicodeScalars.removeLast() }
        return cut + "\n[cut: \(text.utf8.count - limit) more bytes not shown]"
    }
}
