import Foundation
import HappyWire

/// What this phone keeps, written as the daemon's own objects (happy-agent
/// `API.md`; `@slopus/happy-agent-client`'s protocol schemas): the app
/// reads the agent on this phone exactly as it reads a computer's.
enum PhoneAgentWire {
    /// The wire protocol these shapes follow (`HAPPY_AGENT_PROTOCOL_VERSION`).
    static let protocolVersion = 36

    static func number(_ value: Int) -> JSONValue { .number(Double(value)) }

    static func optional(_ value: Int?) -> JSONValue { value.map(number) ?? .null }

    static func mode(_ mode: AgentWire.Mode) -> JSONValue {
        .object([
            "providerId": .string(mode.providerId), "modelId": .string(mode.modelId), "effort": .string(mode.effort),
            "serviceTier": mode.serviceTier.map(JSONValue.string) ?? .null, "permissionMode": .string(mode.permissionMode),
        ])
    }

    // MARK: Messages and runs

    /// The message object. `omitToolData` leaves a tool call's raw
    /// arguments and result out where its presentation shows them.
    static func message(_ message: PhoneMessage, omitToolData: Bool = false) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(message.id), "createdAt": number(message.createdAt)]
        switch message.body {
        case .user(let text, let mode, let delivery, let clientMetadata):
            object["role"] = .string("user")
            object["content"] = .array([.object(["type": .string("text"), "text": .string(text)])])
            object["metadata"] = .object([:])
            object["status"] = .string(message.runId == nil ? "pending" : "accepted")
            object["delivery"] = .string(delivery)
            object["mode"] = Self.mode(mode)
            object["runId"] = message.runId.map(JSONValue.string) ?? .null
            object["profile"] = .null
            if let clientMetadata { object["clientMetadata"] = clientMetadata }
        case .agent(let blocks, let providerId, let modelId):
            object["role"] = .string("agent")
            object["metadata"] = .object(["providerId": .string(providerId), "modelId": .string(modelId)])
            object["content"] = .array(blocks.map { block in
                switch block {
                case .text(let text): .object(["type": .string("text"), "text": .string(text)])
                case .tool(let call): tool(call, omitToolData: omitToolData)
                }
            })
        case .failure(let failure):
            object["role"] = .string("service")
            object["metadata"] = .object([:])
            object["content"] = .array([.object(["type": .string("text"), "text": .string(failure.message)])])
            object["error"] = error(failure)
            object["failure"] = Self.failure(failure)
        }
        return .object(object)
    }

    static func tool(_ call: PhoneToolCall, omitToolData: Bool) -> JSONValue {
        var block: [String: JSONValue] = [
            "type": .string("tool_call"), "id": .string(call.id), "name": .string(call.name), "status": .string(call.status.rawValue),
        ]
        if let presentation = call.presentation { block["presentation"] = presentation }
        if !(omitToolData && call.presentation != nil) {
            block["arguments"] = call.arguments
            if let output = call.output { block["result"] = .object(["output": .string(output)]) }
        }
        return .object(block)
    }

    /// The failed attempt's execution snapshot: the mode, its provider's
    /// family, and no account (an API key names none).
    private static func executed(_ mode: AgentWire.Mode) -> JSONValue {
        guard case .object(var object) = Self.mode(mode) else { return .null }
        object["providerType"] = PhoneProviderKind(rawValue: mode.providerId).map { .string($0.providerType) } ?? .null
        object["account"] = .null
        return .object(object)
    }

    private static func error(_ failure: PhoneFailure) -> JSONValue {
        .object([
            "code": .string(failure.code), "mode": executed(failure.mode), "credentialSource": .null,
            "recovery": .object(["steps": .array([]), "actions": .array([]), "commands": .array([])]),
        ])
    }

    private static func failure(_ failure: PhoneFailure) -> JSONValue {
        var object: [String: JSONValue] = [
            "kind": .string(failure.kind.rawValue), "message": .string(failure.message), "fallbackProviders": .array([]),
        ]
        let kind = PhoneProviderKind(rawValue: failure.mode.providerId)
        let provider: JSONValue = .object([
            "id": .string(failure.mode.providerId), "type": .string(kind?.providerType ?? failure.mode.providerId),
            "vendorName": .string(failure.vendor), "label": .string(kind?.name ?? failure.mode.providerId),
        ])
        switch failure.kind {
        case .signinMissing:
            object["provider"] = provider
            object["product"] = .null
            object["command"] = .null
        case .rateLimited, .providerUnavailable, .network:
            object["provider"] = provider
        case .internal:
            object["detail"] = .string(failure.message)
        }
        switch failure.resolution {
        case .retried(let at)?:
            object["resolution"] = .object(["action": .string("retried"), "at": number(at)])
        case .switched(let at, let providerId, let modelId)?:
            object["resolution"] = .object(["action": .string("switched"), "at": number(at), "providerId": .string(providerId), "modelId": .string(modelId)])
        case nil:
            break
        }
        return .object(object)
    }

    /// The run's metadata, as every run event and history page carries it.
    static func run(_ run: PhoneRun) -> JSONValue {
        var usage: [String: JSONValue] = [:]
        if run.inputTokens > 0 || run.outputTokens > 0 {
            usage[run.providerId] = .object([run.modelId: .object([
                "input": number(run.inputTokens), "output": number(run.outputTokens), "cacheRead": .number(0), "cacheWrite": .number(0),
            ])])
        }
        return .object([
            "id": .string(run.id), "status": .string(run.status.rawValue), "reason": run.reason.map { .string($0.rawValue) } ?? .null,
            "startedAt": number(run.startedAt), "endedAt": optional(run.endedAt), "usage": .object(usage), "costUsd": .null,
        ])
    }

    // MARK: Agents and tasks

    /// The agent object. `status` is what it is doing now, which only the
    /// running server knows; `cursor` the newest event's.
    static func agent(_ chat: PhoneChat, status: String, cursor: String) -> JSONValue {
        .object([
            "id": .string(chat.agentId), "workspaceId": .string(chat.workspaceId), "parentAgentId": .null,
            "subtask": .bool(false), "subtasks": .array([]), "subtaskOrderKey": .null,
            "userVisible": .bool(true), "managedByAnotherAgent": .bool(false), "canSendMessages": .bool(chat.archivedAt == nil),
            "title": .string(chat.name), "titleStatus": .string(chat.named ? "ready" : "idle"),
            "status": .string(status), "wait": .null, "retrying": .null,
            "subagents": .object(["total": .number(0), "running": .number(0)]), "processes": .object(["running": .number(0)]),
            "pendingQuestionId": .null, "unread": unread(chat),
            "lastActivityAt": number(chat.lastActivityAt ?? chat.createdAt), "orderKey": .string(chat.orderKey), "lastCursor": .string(cursor),
            "version": .string(chat.agentVersion), "createdAt": number(chat.createdAt), "updatedAt": number(chat.updatedAt),
            "archivedAt": optional(chat.archivedAt),
        ])
    }

    static func unread(_ chat: PhoneChat) -> JSONValue {
        chat.unreadSince.map { .object(["reason": .string("turn_finished"), "since": number($0), "count": .number(1)]) } ?? .null
    }

    /// The task object, its agent embedded. `canArchive` is the caller's,
    /// so an event's copy leaves it out.
    static func task(_ chat: PhoneChat, agent: JSONValue, workspace: String, forCaller: Bool) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(chat.taskId), "name": .string(chat.name), "folderName": .string("task_" + chat.taskId),
            "ownerUserId": .null, "creatorAgentId": .null, "workspaceId": .string(chat.workspaceId),
            "compute": .object(["type": .string("host"), "path": .string(workspace)]),
            "status": .string(chat.archivedAt == nil ? "active" : "archived"), "agent": agent,
            "version": .string(chat.taskVersion), "createdAt": number(chat.createdAt), "updatedAt": number(chat.updatedAt),
            "archivedAt": optional(chat.archivedAt),
        ]
        if forCaller { object["canArchive"] = .bool(true) }
        return .object(object)
    }

    static func membership(_ chat: PhoneChat) -> JSONValue {
        .object([
            "taskId": .string(chat.taskId), "userId": .null, "orderKey": .string(chat.orderKey),
            "joinedAt": number(chat.createdAt), "unread": .null,
        ])
    }

    static func draft(_ chat: PhoneChat) -> JSONValue {
        let value: JSONValue = chat.draft.map { draft in
            .object([
                "text": .string(draft.text), "providerId": .string(draft.providerId), "modelId": .string(draft.modelId),
                "effort": .string(draft.effort), "serviceTier": draft.serviceTier.map(JSONValue.string) ?? .null,
                "permissionMode": .string(draft.permissionMode),
            ])
        } ?? .null
        return .object(["value": value, "updatedAt": number(chat.draftUpdatedAt)])
    }

    static func setting(_ setting: PhoneAgentStore.Setting) -> JSONValue {
        .object(["key": .string(setting.key), "value": setting.value, "updatedAt": number(setting.updatedAt), "version": .string(setting.version)])
    }

    // MARK: The installation

    static func health(instanceId: String, appVersion: String) -> JSONValue {
        .object([
            "healthy": .bool(true), "ready": .bool(true), "status": .string("ready"),
            "version": .object(["protocol": number(protocolVersion), "daemon": .string(appVersion)]),
            "instanceId": .string(instanceId), "draining": .bool(false), "drainWaitingFor": .array([]), "drain": .null,
            "shuttingDown": .bool(false), "waitingFor": .array([]),
            // None of the optional features: no Feed, plugins, vaults, media, search or environments.
            "capabilities": .object([:]),
        ])
    }

    /// `GET /v0/config`'s object: the installation's name and the model
    /// catalog. Each service is an account, switched on while it has a
    /// model to offer. One with no key yet is still on: a turn on it fails
    /// in the transcript, saying what to set up, where a switched-off
    /// account would only leave the composer with nothing to pick.
    static func config(name: String, settings: PhoneAgentSettings) -> JSONValue {
        var models: [String: JSONValue] = [:]
        var providers: [String: JSONValue] = [:]
        for kind in PhoneProviderKind.allCases {
            let offered = settings.offered(kind)
            for model in offered {
                models[PhoneAgentSettings.catalogId(kind, model.id)] = .object([
                    "name": .string(model.name), "contextWindow": model.contextWindow.map(number) ?? .null, "autoCompactWindow": .null,
                    "efforts": .array([.string(PhoneAgentSettings.effort)]), "defaultEffort": .string(PhoneAgentSettings.effort), "serviceTiers": .array([]),
                ])
            }
            let enabled = !offered.isEmpty
            providers[kind.providerId] = .object([
                "name": .string(kind.name), "type": .string(kind.providerType), "enabled": .bool(enabled), "hidden": .bool(false),
                "models": .array(offered.map { .object(["id": .string(PhoneAgentSettings.catalogId(kind, $0.id)), "enabled": .bool(enabled)]) }),
            ])
        }
        let start = settings.startModel(settings.active)
        return .object([
            "defaults": .object([
                "providerId": .string(settings.active.providerId),
                "modelId": .string(start.map { PhoneAgentSettings.catalogId(settings.active, $0.id) } ?? ""),
                "effort": .string(PhoneAgentSettings.effort), "permissionMode": .string("auto"),
            ]),
            "node": .object(["name": .string(name), "avatar": .null]),
            "models": .object(models),
            "providers": .object(providers),
        ])
    }

    /// The one person of a standalone installation: no team user.
    static func profile() -> JSONValue {
        .object(["userId": .null, "name": .string(""), "photo": .null])
    }
}

extension PhoneAgentSettings {
    /// The one effort a model here takes: neither API is sent one.
    static let effort = "medium"
}
