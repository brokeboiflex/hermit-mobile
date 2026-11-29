#if canImport(JavaScriptCore)
import Foundation
import HappyWire
import JavaScriptCore

/// `js_eval`: a short JavaScript snippet in a JavaScriptCore context made
/// for that one call and thrown away after it.
///
/// What the snippet has: the language itself and `console.log`, whose
/// lines come back with the result. What it doesn't: no network, no files,
/// no timers, no modules, and no object of the app's: the context is given
/// one function, which appends a string to this call's output. It can't
/// outlive its time limit: JavaScriptCore's own watchdog ends it, checking
/// every `slice` of script time whether the limit passed or the call was
/// cancelled.
///
/// The watchdog (`JSContextGroupSetExecutionTimeLimit`) is exported by
/// JavaScriptCore but declared in none of its public headers, so it is
/// looked up by name. Where it can't be found the tool refuses to run
/// rather than run something it couldn't stop.
struct ScriptTool: PhoneTool {
    var defaultSeconds: Double = 3
    var maxSeconds: Double = 10
    var maxOutputBytes = 32 * 1024

    let name = "js_eval"
    let summary = "Runs a short JavaScript snippet on this phone and returns what console.log printed and the value of the last expression. Plain JavaScript only: no network, files, timers or modules. Stopped after a few seconds."
    let parameters = ToolSchema.object([
        "code": ToolSchema.string("The JavaScript to run."),
        "timeout_seconds": ToolSchema.integer("The time limit, 1 to 10 seconds. 3 unless given."),
    ], required: ["code"])
    let changesThings = false

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let read = ToolArguments(arguments)
        let code = try read.string("code")
        let seconds = min(maxSeconds, max(1, Double(try read.optionalInt("timeout_seconds") ?? Int(defaultSeconds))))
        guard ScriptWatchdog.available else { throw PhoneToolFailure("JavaScript can't be run safely on this system, so it wasn't run.") }
        let stop = ScriptStop(deadline: Date().addingTimeInterval(seconds))
        let limit = maxOutputBytes
        let outcome: ScriptOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<ScriptOutcome, Never>) in
                // A thread of its own: the script may spin for its whole limit.
                let thread = Thread { done.resume(returning: ScriptRunner.run(code, stop: stop, outputLimit: limit)) }
                thread.stackSize = 4 * 1024 * 1024
                thread.name = "js_eval"
                thread.start()
            }
        } onCancel: {
            stop.cancel()
        }
        try Task.checkCancellation()
        switch outcome {
        case .finished(let text): return PhoneToolOutput(text: text)
        case .threw(let text): throw PhoneToolFailure(text)
        case .timedOut(let printed):
            throw PhoneToolFailure("The script was stopped after \(Int(seconds)) second\(Int(seconds) == 1 ? "" : "s")." + (printed.isEmpty ? "" : "\nIt printed:\n\(printed)"))
        }
    }
}

enum ScriptOutcome: Sendable {
    case finished(String)
    case threw(String)
    case timedOut(printed: String)
}

/// When a script must end: its deadline, or the call's cancellation; and
/// whether the watchdog ended it.
final class ScriptStop: @unchecked Sendable {
    private let lock = NSLock()
    private let deadline: Date
    private var cancelled = false
    private var ended = false

    init(deadline: Date) { self.deadline = deadline }

    func cancel() { lock.withLock { cancelled = true } }

    /// Asked by the watchdog each slice: true ends the script, and is remembered.
    func shouldEnd() -> Bool {
        lock.withLock {
            if cancelled || Date() >= deadline { ended = true }
            return ended
        }
    }

    /// Whether the watchdog ended the script.
    var endedScript: Bool { lock.withLock { ended } }
}

/// JavaScriptCore's execution time limit, found by name.
enum ScriptWatchdog {
    typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    typealias ClearLimit = @convention(c) (JSContextGroupRef?) -> Void

    static let setLimit: SetLimit? = symbol("JSContextGroupSetExecutionTimeLimit")
    static let clearLimit: ClearLimit? = symbol("JSContextGroupClearExecutionTimeLimit")
    static var available: Bool { setLimit != nil && clearLimit != nil }

    /// How much script time passes between two looks at `ScriptStop`.
    static let slice = 0.05

    private static func symbol<T>(_ name: String) -> T? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }
}

/// The watchdog's question, each slice: end the script now? A check that
/// answers no sets the limit again itself: on the systems this was run on
/// (macOS 15, iOS 26), JavaScriptCore asks only once per limit set.
private func scriptWatchdogCheck(_ context: JSContextRef?, _ pointer: UnsafeMutableRawPointer?) -> Bool {
    guard let pointer, let context, let setLimit = ScriptWatchdog.setLimit else { return true }
    if Unmanaged<ScriptStop>.fromOpaque(pointer).takeUnretainedValue().shouldEnd() { return true }
    setLimit(JSContextGetGroup(context), ScriptWatchdog.slice, scriptWatchdogCheck, pointer)
    return false
}

enum ScriptRunner {
    /// Runs `code` to its end, its exception, or `stop`. Synchronous: call
    /// it on a thread that may be held for the script's whole limit.
    static func run(_ code: String, stop: ScriptStop, outputLimit: Int) -> ScriptOutcome {
        guard let setLimit = ScriptWatchdog.setLimit, let clearLimit = ScriptWatchdog.clearLimit,
              let machine = JSVirtualMachine(), let context = JSContext(virtualMachine: machine) else {
            return .threw("JavaScript could not be started.")
        }
        let printed = Printed(limit: outputLimit)
        let log: @convention(block) (String) -> Void = { printed.add($0) }
        context.setObject(unsafeBitCast(log, to: AnyObject.self), forKeyedSubscript: "__print" as NSString)
        // console.log over the one function, which then leaves the global scope.
        context.evaluateScript("""
            (function (print) {
                var show = function (value) {
                    if (typeof value === 'string') return value;
                    try { var json = JSON.stringify(value); if (json !== undefined) return json; } catch (error) {}
                    return String(value);
                };
                var line = function () { print(Array.prototype.map.call(arguments, show).join(' ')); };
                globalThis.console = { log: line, info: line, warn: line, error: line, debug: line };
            })(__print);
            delete globalThis.__print;
            """)
        let group = JSContextGetGroup(context.jsGlobalContextRef)
        let held = Unmanaged.passRetained(stop)
        defer { held.release() }
        setLimit(group, ScriptWatchdog.slice, scriptWatchdogCheck, held.toOpaque())
        defer { clearLimit(group) }
        let value = context.evaluateScript(code)
        // Ended by the watchdog: not an exception a script can catch, and not an answer.
        if stop.endedScript { return .timedOut(printed: printed.text) }
        if let exception = context.exception {
            let message = exception.toString() ?? "JavaScript error"
            let lines = printed.text
            return .threw(lines.isEmpty ? message : "\(message)\nIt printed:\n\(lines)")
        }
        var result = "undefined"
        if let value, !value.isUndefined {
            if value.isString { result = value.toString() ?? "" }
            else if let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value]), json.isString { result = json.toString() ?? "" }
            else { result = value.toString() ?? "undefined" }
        }
        let lines = printed.text
        return .finished(ToolOutputText.bounded(lines.isEmpty ? "=> \(result)" : "\(lines)\n=> \(result)", limit: outputLimit))
    }

    /// What `console.log` printed, kept up to a limit.
    private final class Printed: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var lines: [String] = []
        private var size = 0

        init(limit: Int) { self.limit = limit }

        func add(_ line: String) {
            lock.withLock {
                guard size <= limit else { return }
                size += line.utf8.count + 1
                lines.append(line)
            }
        }

        var text: String { lock.withLock { lines.joined(separator: "\n") } }
    }
}
#endif
