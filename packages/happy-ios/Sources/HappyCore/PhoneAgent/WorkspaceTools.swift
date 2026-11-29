import Foundation
import HappyWire

/// The file tools: list, read, write, edit and search, all inside one
/// `PhoneWorkspace`. Each shows in the transcript as the daemon's own
/// presentation: an `exploration` for the three that only look, a
/// `file_diff` for the two that change a file.
enum WorkspaceTools {
    static let maxReadBytes = 2 * 1024 * 1024
    static let maxWriteBytes = 1024 * 1024
    static let maxOutputBytes = 64 * 1024

    static func all(_ workspace: PhoneWorkspace) -> [any PhoneTool] {
        [ListFiles(workspace: workspace), ReadFile(workspace: workspace), WriteFile(workspace: workspace),
         EditFile(workspace: workspace), SearchFiles(workspace: workspace)]
    }

    static let pathNote = "Paths are relative to the workspace folder; a leading / also means the workspace. `..` is not allowed."

    /// A text file's contents, refused when it is a folder, too big or not UTF-8.
    static func text(at place: PhoneWorkspace.Place) throws -> String {
        var isDirectory: ObjCBool = false
        guard place.exists, FileManager.default.fileExists(atPath: place.url.path, isDirectory: &isDirectory) else {
            throw PhoneToolFailure("No file at `\(place.path)`.")
        }
        guard !isDirectory.boolValue else { throw PhoneToolFailure("`\(place.path)` is a folder, not a file.") }
        let size = (try? FileManager.default.attributesOfItem(atPath: place.url.path)[.size] as? Int) ?? 0
        guard size <= maxReadBytes else { throw PhoneToolFailure("`\(place.path)` is \(size) bytes, over the \(maxReadBytes) byte limit.") }
        guard let data = try? Data(contentsOf: place.url) else { throw PhoneToolFailure("`\(place.path)` can't be read.") }
        guard let text = String(data: data, encoding: .utf8) else { throw PhoneToolFailure("`\(place.path)` is not UTF-8 text.") }
        return text
    }

    static func exploration(_ operation: [String: JSONValue]) -> JSONValue {
        .object(["type": .string("exploration"), "operations": .array([.object(operation)])])
    }
}

struct ListFiles: PhoneTool {
    let workspace: PhoneWorkspace
    let name = "list_files"
    let summary = "Lists the files and folders in one folder of the workspace on this phone. " + WorkspaceTools.pathNote
    let parameters = ToolSchema.object(["path": ToolSchema.string("The folder to list. Omit for the workspace itself.")])
    let changesThings = false
    static let maxEntries = 500

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let place = try workspace.place(try ToolArguments(arguments).optionalString("path") ?? "")
        var isDirectory: ObjCBool = false
        guard place.exists, FileManager.default.fileExists(atPath: place.url.path, isDirectory: &isDirectory) else {
            throw PhoneToolFailure("No folder at `\(place.path)`.")
        }
        guard isDirectory.boolValue else { throw PhoneToolFailure("`\(place.path)` is a file, not a folder.") }
        let names = try FileManager.default.contentsOfDirectory(atPath: place.url.path).sorted()
        var lines: [String] = []
        for name in names.prefix(Self.maxEntries) {
            let path = place.url.appendingPathComponent(name).path
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            switch attributes?[.type] as? FileAttributeType {
            case .typeDirectory?: lines.append(name + "/")
            case .typeSymbolicLink?: lines.append(name + " (link)")
            default: lines.append("\(name) (\((attributes?[.size] as? Int) ?? 0) bytes)")
            }
        }
        if names.count > Self.maxEntries { lines.append("[\(names.count - Self.maxEntries) more not shown]") }
        let text = lines.isEmpty ? "The folder is empty." : lines.joined(separator: "\n")
        return PhoneToolOutput(text: text, presentation: WorkspaceTools.exploration(["kind": .string("list"), "target": .string(place.path)]))
    }
}

struct ReadFile: PhoneTool {
    let workspace: PhoneWorkspace
    let name = "read_file"
    let summary = "Reads a UTF-8 text file from the workspace on this phone. " + WorkspaceTools.pathNote
    let parameters = ToolSchema.object([
        "path": ToolSchema.string("The file to read."),
        "start_line": ToolSchema.integer("The first line to return, counting from 1. Omit to start at the top."),
        "line_count": ToolSchema.integer("How many lines to return. Omit for the rest of the file."),
    ], required: ["path"])
    let changesThings = false

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let arguments = ToolArguments(arguments)
        let place = try workspace.place(try arguments.string("path"))
        var text = try WorkspaceTools.text(at: place)
        let start = try arguments.optionalInt("start_line"), count = try arguments.optionalInt("line_count")
        if start != nil || count != nil {
            guard (start ?? 1) >= 1, (count ?? 1) >= 1 else { throw PhoneToolFailure("`start_line` and `line_count` must be 1 or more.") }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let first = min((start ?? 1) - 1, lines.count)
            let last = count.map { min(first + $0, lines.count) } ?? lines.count
            text = lines[first..<last].joined(separator: "\n")
        }
        return PhoneToolOutput(text: ToolOutputText.bounded(text, limit: WorkspaceTools.maxOutputBytes),
                               presentation: WorkspaceTools.exploration(["kind": .string("read"), "name": .string(place.path)]))
    }
}

struct WriteFile: PhoneTool {
    let workspace: PhoneWorkspace
    let name = "write_file"
    let summary = "Creates a text file in the workspace on this phone, or replaces one that is there, making its folders as needed. " + WorkspaceTools.pathNote
    let parameters = ToolSchema.object([
        "path": ToolSchema.string("The file to write."),
        "content": ToolSchema.string("The file's whole new contents."),
    ], required: ["path", "content"])
    let changesThings = true

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let arguments = ToolArguments(arguments)
        let place = try workspace.place(try arguments.string("path"))
        let content = try arguments.string("content")
        guard place.path != "." else { throw PhoneToolFailure("Name a file to write, not the workspace itself.") }
        guard content.utf8.count <= WorkspaceTools.maxWriteBytes else {
            throw PhoneToolFailure("The content is \(content.utf8.count) bytes, over the \(WorkspaceTools.maxWriteBytes) byte limit.")
        }
        var isDirectory: ObjCBool = false
        let present = place.exists && FileManager.default.fileExists(atPath: place.url.path, isDirectory: &isDirectory)
        guard !(present && isDirectory.boolValue) else { throw PhoneToolFailure("`\(place.path)` is a folder.") }
        // What was there, when it was text: the diff's other side.
        let before = present ? try? WorkspaceTools.text(at: place) : nil
        do {
            try FileManager.default.createDirectory(at: place.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: place.url, options: .atomic)
        } catch {
            throw PhoneToolFailure("`\(place.path)` could not be written: \(error.localizedDescription)")
        }
        let verb = present ? "Replaced" : "Created"
        return PhoneToolOutput(text: "\(verb) `\(place.path)` (\(content.utf8.count) bytes).",
                               presentation: LineDiff.presentation(path: place.path, before: present ? before ?? "" : nil, after: content))
    }
}

struct EditFile: PhoneTool {
    let workspace: PhoneWorkspace
    let name = "edit_file"
    let summary = "Replaces exact text in a file of the workspace on this phone. `old_text` must match the file exactly and, unless `replace_all` is true, exactly once. " + WorkspaceTools.pathNote
    let parameters = ToolSchema.object([
        "path": ToolSchema.string("The file to edit."),
        "old_text": ToolSchema.string("The exact text to replace."),
        "new_text": ToolSchema.string("The text to put in its place."),
        "replace_all": ToolSchema.boolean("Replace every occurrence instead of requiring exactly one."),
    ], required: ["path", "old_text", "new_text"])
    let changesThings = true

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let arguments = ToolArguments(arguments)
        let place = try workspace.place(try arguments.string("path"))
        let old = try arguments.string("old_text"), new = try arguments.string("new_text")
        let all = try arguments.optionalBool("replace_all") ?? false
        guard !old.isEmpty else { throw PhoneToolFailure("`old_text` is empty. Use write_file to create a file.") }
        guard old != new else { throw PhoneToolFailure("`old_text` and `new_text` are the same.") }
        let before = try WorkspaceTools.text(at: place)
        let count = before.components(separatedBy: old).count - 1
        guard count > 0 else { throw PhoneToolFailure("`old_text` was not found in `\(place.path)`. Read the file and match its text exactly.") }
        guard count == 1 || all else {
            throw PhoneToolFailure("`old_text` occurs \(count) times in `\(place.path)`. Include more surrounding text, or set replace_all.")
        }
        let after = before.replacingOccurrences(of: old, with: new)
        guard after.utf8.count <= WorkspaceTools.maxWriteBytes else { throw PhoneToolFailure("The edited file would be over the \(WorkspaceTools.maxWriteBytes) byte limit.") }
        do { try Data(after.utf8).write(to: place.url, options: .atomic) }
        catch { throw PhoneToolFailure("`\(place.path)` could not be written: \(error.localizedDescription)") }
        return PhoneToolOutput(text: "Edited `\(place.path)`: \(count) replacement\(count == 1 ? "" : "s").",
                               presentation: LineDiff.presentation(path: place.path, before: before, after: after))
    }
}

struct SearchFiles: PhoneTool {
    let workspace: PhoneWorkspace
    let name = "search_files"
    let summary = "Searches the text files of the workspace on this phone for a phrase, ignoring case, and returns matching lines as path:line: text. " + WorkspaceTools.pathNote
    let parameters = ToolSchema.object([
        "query": ToolSchema.string("The text to look for, or a regular expression when `regex` is true."),
        "path": ToolSchema.string("The folder to search. Omit for the whole workspace."),
        "regex": ToolSchema.boolean("Treat `query` as a regular expression."),
    ], required: ["query"])
    let changesThings = false
    static let maxFiles = 2000
    static let maxMatches = 200
    static let maxFileBytes = 1024 * 1024
    static let maxLineCharacters = 300

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let arguments = ToolArguments(arguments)
        let query = try arguments.string("query")
        guard !query.isEmpty else { throw PhoneToolFailure("`query` is empty.") }
        let place = try workspace.place(try arguments.optionalString("path") ?? "")
        guard place.exists else { throw PhoneToolFailure("No folder at `\(place.path)`.") }
        let pattern: NSRegularExpression?
        if try arguments.optionalBool("regex") == true {
            guard let made = try? NSRegularExpression(pattern: query, options: [.caseInsensitive]) else { throw PhoneToolFailure("`query` is not a valid regular expression.") }
            pattern = made
        } else {
            pattern = nil
        }
        let base = try workspace.realRoot()
        var matches: [String] = []
        var scanned = 0
        var cut = false
        // Links are never followed: a file is read only at its own real place.
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = FileManager.default.enumerator(at: place.url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        search: while let next = files?.nextObject() {
            try Task.checkCancellation()
            guard let file = next as? URL, let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= Self.maxFileBytes else { continue }
            guard scanned < Self.maxFiles else { cut = true; break }
            scanned += 1
            guard let real = PhoneWorkspace.realPath(file.path), PhoneWorkspace.contains(base, real),
                  let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { continue }
            let shown = real == base ? "." : String(real.dropFirst(base.count + 1))
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = String(line)
                let found = pattern.map { $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil }
                    ?? (line.range(of: query, options: [.caseInsensitive]) != nil)
                guard found else { continue }
                guard matches.count < Self.maxMatches else { cut = true; break search }
                matches.append("\(shown):\(index + 1): \(line.prefix(Self.maxLineCharacters))")
            }
        }
        var text = matches.isEmpty ? "No matches in \(scanned) file\(scanned == 1 ? "" : "s")." : matches.joined(separator: "\n")
        if cut { text += "\n[more matches not shown: narrow the search]" }
        return PhoneToolOutput(text: ToolOutputText.bounded(text, limit: WorkspaceTools.maxOutputBytes), presentation: WorkspaceTools.exploration([
            "kind": .string("search"), "command": .string("search \(query) in \(place.path)"), "query": .string(query), "path": .string(place.path),
        ]))
    }
}

/// A file's change as the daemon's `file_diff` presentation: the lines both
/// sides share at the top and the bottom are left out, and what is between
/// is one hunk, with a few lines of context.
enum LineDiff {
    static let context = 3
    static let maxLines = 500
    static let maxLineCharacters = 2000

    /// `before` nil: the file is new, every line an addition.
    static func presentation(path: String, before: String?, after: String) -> JSONValue {
        let new = lines(after)
        guard let before else {
            let shown = new.prefix(maxLines)
            var file: [String: JSONValue] = [
                "path": .string(path), "kind": .string("add"), "added": .number(Double(new.count)), "deleted": .number(0),
                "hunks": new.isEmpty ? .array([]) : .array([hunk(oldStart: 0, newStart: 1, shown.map { ("add", $0) })]),
            ]
            if new.count > shown.count { file["omittedLines"] = .number(Double(new.count - shown.count)) }
            return .object(["type": .string("file_diff"), "files": .array([.object(file)])])
        }
        let old = lines(before)
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let removed = old[head..<(old.count - tail)], added = new[head..<(new.count - tail)]
        var file: [String: JSONValue] = [
            "path": .string(path), "kind": .string("update"),
            "added": .number(Double(added.count)), "deleted": .number(Double(removed.count)), "hunks": .array([]),
        ]
        if !removed.isEmpty || !added.isEmpty {
            let above = old[max(0, head - context)..<head]
            let below = old[(old.count - tail)..<min(old.count, old.count - tail + context)]
            let all = above.map { ("context", $0) } + removed.map { ("delete", $0) } + added.map { ("add", $0) } + below.map { ("context", $0) }
            let start = head - above.count + 1
            file["hunks"] = .array([hunk(oldStart: start, newStart: start, Array(all.prefix(maxLines)))])
            if all.count > maxLines { file["omittedLines"] = .number(Double(all.count - maxLines)) }
        }
        return .object(["type": .string("file_diff"), "files": .array([.object(file)])])
    }

    /// The text's lines; the newline that ends a file makes no extra one.
    static func lines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func hunk(oldStart: Int, newStart: Int, _ lines: [(String, String)]) -> JSONValue {
        .object([
            "oldStart": .number(Double(oldStart)), "newStart": .number(Double(newStart)),
            "lines": .array(lines.map { kind, text in
                .object(["kind": .string(kind), "text": .string(String(text.prefix(maxLineCharacters)))])
            }),
        ])
    }
}
