import Foundation
import HappyWire

/// A computer the person paired with this app, as the agent may name it.
public struct PairedComputer: Equatable, Sendable {
    public var id: String
    public var name: String
    /// False once its pairing was revoked: it must be paired again first.
    public var usable: Bool

    public init(id: String, name: String, usable: Bool = true) {
        self.id = id
        self.name = name
        self.usable = usable
    }
}

/// The person's paired computers, and running a prompt on one of them.
/// The app's is `PairedComputers`, over its agent connections; tests
/// script it.
public protocol ComputerDirectory: Sendable {
    func computers() async -> [PairedComputer]
    /// Runs `prompt` as a new task on the computer and returns its agent's
    /// final answer. Cancelling the task stops the work there too.
    func run(_ prompt: String, on computerId: String) async throws -> String
}

/// `delegate_to_computer`: hands work to one of the person's paired
/// computers, where a full agent with a shell and their projects runs it,
/// and brings the answer back. With no prompt it lists the computers.
struct DelegateTool: PhoneTool {
    let directory: any ComputerDirectory
    var maxOutputBytes = 64 * 1024

    static let nonePaired = "No computer is paired with this app, so there is nowhere to delegate to. To pair one, open the account menu on Home, choose Add, and scan the code shown on the computer."

    let name = "delegate_to_computer"
    let summary = "Hands a task to one of the person's paired computers, where a full coding agent with a shell and their projects runs it, and returns that agent's final answer. Use it for work this phone can't do: running commands, building, testing, or anything in a repository. Call it with no arguments to list the paired computers. The computer's agent sees only `prompt`, so make it complete."
    let parameters = ToolSchema.object([
        "computer": ToolSchema.string("The computer's name or id, as the list gives it. Optional when exactly one is paired."),
        "prompt": ToolSchema.string("The whole task for the computer's agent. Omit to list the computers."),
    ])
    let changesThings = true

    func run(_ arguments: JSONValue) async throws -> PhoneToolOutput {
        let read = ToolArguments(arguments)
        let prompt = try read.optionalString("prompt")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let wanted = try read.optionalString("computer")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let computers = await directory.computers()
        guard !prompt.isEmpty else {
            // Asked what there is: an answer, not a failure.
            return PhoneToolOutput(text: computers.isEmpty ? Self.nonePaired : "Paired computers:\n" + Self.list(computers))
        }
        guard !computers.isEmpty else { throw PhoneToolFailure(Self.nonePaired) }
        let computer = try Self.choose(wanted, from: computers)
        guard computer.usable else { throw PhoneToolFailure("\(computer.name) is no longer paired with this app. Pair it again, then retry.") }
        let answer = try await directory.run(prompt, on: computer.id)
        return PhoneToolOutput(text: ToolOutputText.bounded("\(computer.name) answered:\n\n\(answer)", limit: maxOutputBytes))
    }

    static func list(_ computers: [PairedComputer]) -> String {
        computers.map { "- \($0.name) (id: \($0.id))\($0.usable ? "" : " [needs pairing again]")" }.joined(separator: "\n")
    }

    /// The computer `wanted` names: by id, by its whole name, or by the
    /// only name that contains it, whatever the case. With nothing wanted,
    /// the only one there is.
    static func choose(_ wanted: String, from computers: [PairedComputer]) throws -> PairedComputer {
        if wanted.isEmpty {
            guard computers.count == 1, let only = computers.first else {
                throw PhoneToolFailure("More than one computer is paired. Say which with `computer`:\n" + list(computers))
            }
            return only
        }
        if let exact = computers.first(where: { $0.id == wanted }) { return exact }
        let lower = wanted.lowercased()
        let named = computers.filter { $0.name.lowercased() == lower }
        if named.count == 1 { return named[0] }
        let partial = computers.filter { $0.name.lowercased().contains(lower) }
        if named.isEmpty, partial.count == 1 { return partial[0] }
        let reason = named.count > 1 || partial.count > 1 ? "More than one paired computer matches `\(wanted)`. Use its id:" : "No paired computer is called `\(wanted)`. The paired computers are:"
        throw PhoneToolFailure(reason + "\n" + list(computers))
    }
}

/// One prompt run on a paired computer through its own API, as the app
/// itself would: a task made (`POST /v0/tasks`), the prompt sent to its
/// agent (`POST /v0/agents/:id/send`) under the person's own starting
/// model there, and its history read until the run that took the prompt
/// has ended (`GET /v0/agents/:id/messages`). The task stays on the
/// computer, where the person can open it.
enum ComputerTask {
    static func run(_ prompt: String, client: AgentClient, poll: Duration = .milliseconds(1500), limit: Duration = .seconds(900)) async throws -> String {
        let agentId: String
        let messageId = ClientID.make()
        do {
            agentId = try await client.createTask(Identity.make(), mutationId: ClientID.make())
            let mode = try await client.defaultMode(await preferences(client))
            try await client.sendMessage(agentId, id: messageId, text: prompt, images: [], mode: mode)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PhoneToolFailure("The computer could not be reached or refused the task: \(describe(error))")
        }
        let deadline = ContinuousClock.now + limit
        do {
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: poll)
                // A read that fails is tried again: the tunnel may be coming back.
                guard let page = try? await client.messages(agentId, limit: 50) else {
                    try Task.checkCancellation()
                    continue
                }
                guard let run = page.runs.last(where: { $0.messages?.contains { $0.id == messageId } == true }), run.status != "running" else { continue }
                return try answer(run)
            }
        } catch is CancellationError {
            // Stopped here, so stopped there.
            _ = try? await client.abort(agentId)
            throw CancellationError()
        }
        throw PhoneToolFailure("The computer has not finished after \(limit.components.seconds / 60) minutes. The task is still running there; open it on the computer to see how it ends.")
    }

    /// The person's own model preferences on that computer; none read, the
    /// computer's defaults.
    private static func preferences(_ client: AgentClient) async -> ModelPreferences {
        guard let answer = try? await client.decode(JSONValue.self, "GET", "/v0/user-settings") else { return ModelPreferences([:]) }
        var settings: [String: JSONValue] = [:]
        for setting in answer["settings"]?.arrayValue ?? [] {
            if let key = setting["key"]?.stringValue, let value = setting["value"] { settings[key] = value }
        }
        return ModelPreferences(settings)
    }

    /// What the ended run came to: its agent's last words, or why it has none.
    static func answer(_ run: AgentWire.Run) throws -> String {
        let messages = run.messages ?? []
        let text = messages.last { $0.role == "agent" && $0.content.contains { if case .text(let text) = $0 { !text.isEmpty } else { false } } }
            .map { message in
                message.content.compactMap { block -> String? in if case .text(let text) = block { text } else { nil } }.joined(separator: "\n\n")
            }
        if run.status == "completed", let text { return text }
        if let failure = messages.reversed().lazy.compactMap({ Failure.of($0) }).first {
            throw PhoneToolFailure("The computer's agent failed: \(failure.reason)")
        }
        switch run.status {
        case "aborted": throw PhoneToolFailure("The task was stopped on the computer before it finished." + (text.map { " Its last words:\n\($0)" } ?? ""))
        case "failed": throw PhoneToolFailure("The computer's agent failed without saying why.")
        default: return text ?? "The computer's agent finished without writing an answer."
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case AgentClientError.revoked: "this phone's pairing with it was revoked."
        case AgentClientError.status(let status, _, let message): message ?? "HTTP \(status)."
        case AgentClientError.invalidResponse: "its answer could not be read."
        default: error.localizedDescription
        }
    }
}

/// The app's paired computers: every agent connection but the one that
/// is this phone itself.
public final class PairedComputers: ComputerDirectory, Sendable {
    private let connections: @MainActor @Sendable () -> AgentConnections?

    public init(connections: @escaping @MainActor @Sendable () -> AgentConnections?) {
        self.connections = connections
    }

    public func computers() async -> [PairedComputer] {
        await MainActor.run {
            guard let connections = connections() else { return [] }
            return connections.accounts.filter { !connections.isThisDevice($0.id) }.sorted { $0.addedAt < $1.addedAt }
                .map { PairedComputer(id: $0.id, name: $0.name, usable: !$0.revoked) }
        }
    }

    public func run(_ prompt: String, on computerId: String) async throws -> String {
        // A client of its own, closed when the work ends: it shares nothing
        // with the open connection's engine.
        let client = await MainActor.run { () -> AgentClient? in
            guard let connections = connections(), !connections.isThisDevice(computerId) else { return nil }
            return connections.agentClient(for: computerId)
        }
        guard let client else { throw PhoneToolFailure("That computer is no longer paired with this app.") }
        do {
            let answer = try await ComputerTask.run(prompt, client: client)
            await client.close()
            return answer
        } catch {
            await client.close()
            throw error
        }
    }
}
