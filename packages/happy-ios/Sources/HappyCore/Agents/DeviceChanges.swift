import Foundation
import HappyWire

public struct DeviceClientLease: Sendable {
    public let client: AgentClient
    public let ownsClient: Bool

    public init(client: AgentClient, ownsClient: Bool = false) {
        self.client = client
        self.ownsClient = ownsClient
    }

    public func release() async {
        if ownsClient { await client.close() }
    }
}

/// Supplies paired computers and their `AgentClient`s to `DeviceChanges` without
/// coupling `DeviceChanges` to UIKit or live transports.
public protocol DeviceChangesHost: Sendable {
    func thisPhone() async -> ThisPhoneInfo
    func pairedComputers() async -> [PairedComputerInfo]
    func leaseClient(forConnectionId id: String) async -> DeviceClientLease?
    func didDiscoverIdentity(connectionId: String, nodeId: String, platform: String?, name: String?) async
    func didReadNodes(connectionId: String, response: MeshNodeListResponse) async
    func didRevokeSelf(connectionId: String) async
}

/// Carries out device-map pair changes using the phone's own credentials on both
/// ends, persists pending changes in an outbox in app storage, retries them on
/// foreground and connection changes (never polling), and sends the phone's
/// `PUT /v0/mesh/phone` report to every paired computer.
///
/// Security invariant: pairing codes returned by `POST /v0/mesh/pairing/invitations`
/// exist only as local variables in memory during `pair(...)`, are never logged,
/// displayed, or persisted, and every open invitation is cancelled on failure.
public actor DeviceChanges {
    public static let outboxFileName = "device-changes-outbox.json"

    private let host: any DeviceChangesHost
    private let outboxFile: URL?
    private let acceptDeadline: Duration
    private var outbox: [PendingDeviceChange] = []
    private var loaded = false
    private var processing = false
    private var needsAnotherPass = false
    private var watchers: [UUID: AsyncStream<[PendingDeviceChange]>.Continuation] = [:]
    /// Last report JSON hash sent per `nodeId`, so redundant connection notifications don't spam unchanged PUTs.
    private var lastReported: [String: MeshPhoneReportRequest] = [:]

    public init(host: any DeviceChangesHost, directory: URL?, acceptDeadline: Duration = AgentClient.meshAcceptDeadline) {
        self.host = host
        self.outboxFile = directory?.appendingPathComponent(Self.outboxFileName)
        self.acceptDeadline = acceptDeadline
    }

    /// Loads persisted outbox entries once.
    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let outboxFile, let data = try? Data(contentsOf: outboxFile),
              let saved = try? JSONDecoder().decode([PendingDeviceChange].self, from: data) else { return }
        outbox = saved
    }

    public func currentOutbox() -> [PendingDeviceChange] {
        loadIfNeeded()
        return outbox
    }

    /// Streams the current outbox immediately and every subsequent update.
    public func followOutbox() -> AsyncStream<[PendingDeviceChange]> {
        loadIfNeeded()
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: [PendingDeviceChange].self, bufferingPolicy: .bufferingNewest(1))
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeWatcher(id) }
        }
        continuation.yield(outbox)
        return stream
    }

    private func removeWatcher(_ id: UUID) {
        watchers.removeValue(forKey: id)
    }

    private func persistAndNotify() {
        if let outboxFile {
            try? FileManager.default.createDirectory(at: outboxFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(outbox) {
                try? data.write(to: outboxFile, options: .atomic)
            }
        }
        let snapshot = outbox
        for continuation in watchers.values {
            continuation.yield(snapshot)
        }
    }

    // MARK: Triggers (no polling)

    /// App came to the foreground: re-send the phone report to every paired
    /// computer and drain pending outbox changes.
    public func foreground() async {
        loadIfNeeded()
        await sendPhoneReports(force: true)
        await processOutbox()
    }

    /// A paired computer connected, disconnected, was added, or was removed.
    public func connectionChanged() async {
        loadIfNeeded()
        await sendPhoneReports(force: false)
        await processOutbox()
    }

    /// Right after a new pairing completed: send the phone report to every
    /// paired computer (including the newly paired one).
    public func afterPairing() async {
        loadIfNeeded()
        await sendPhoneReports(force: true)
        await processOutbox()
    }

    // MARK: Pair change commands

    /// Requests a desired state `want` for `(a, b)`, when the pair's current state is known.
    /// A newer change replaces any older pending one for the pair.
    /// Asking for the pair's current state cancels any pending change.
    public func request(a: String, b: String, want: LinkWant, current: LinkWant) async {
        await request(a: a, b: b, want: want, knownCurrent: Optional.some(current))
    }

    /// Requests a desired state `want` for `(a, b)` without checking against a known current state.
    public func request(a: String, b: String, want: LinkWant) async {
        await request(a: a, b: b, want: want, knownCurrent: nil)
    }

    private func request(a: String, b: String, want: LinkWant, knownCurrent: LinkWant?) async {
        guard a != b, !a.isEmpty, !b.isEmpty else { return }
        loadIfNeeded()
        let canonical = DevicePair.canonical(a, b, want: want)
        if let current = knownCurrent {
            let canonicalCurrent = DevicePair.canonical(a, b, want: current).want
            if canonicalCurrent == canonical.want {
                // Asking for the current state cancels any pending change.
                outbox.removeAll { $0.pair == canonical.pair }
                persistAndNotify()
                await cancelDaemonPendingIfAny(pair: canonical.pair, current: canonical.want)
                return
            }
        }
        let entry = PendingDeviceChange(
            a: canonical.pair.a,
            b: canonical.pair.b,
            want: canonical.want,
            waitingFor: [],
            idempotencyKey: ClientID.make(),
            failure: nil,
            fromPhoneOutbox: true
        )
        outbox.removeAll { $0.pair == canonical.pair }
        outbox.append(entry)
        persistAndNotify()
        await processOutbox()
    }

    /// Retries a failed change for `(a, b)`, reusing its original `idempotencyKey`.
    public func retry(a: String, b: String) async {
        loadIfNeeded()
        let pair = DevicePair(a, b)
        guard let index = outbox.firstIndex(where: { $0.pair == pair }) else { return }
        outbox[index].failure = nil
        persistAndNotify()
        await processOutbox()
    }

    /// Cancels a pending or failed change in the phone's outbox.
    public func cancel(a: String, b: String) async {
        loadIfNeeded()
        let pair = DevicePair(a, b)
        guard outbox.contains(where: { $0.pair == pair }) else { return }
        outbox.removeAll { $0.pair == pair }
        persistAndNotify()
    }

    /// Flow A: "Phone and my other computers" — links `newNodeId` both ways with every other computer.
    public func linkWithOtherComputers(newNodeId: String, otherNodeIds: [String]) async {
        loadIfNeeded()
        let uniqueOthers = Array(Set(otherNodeIds.filter { !$0.isEmpty && $0 != newNodeId })).sorted()
        guard !uniqueOthers.isEmpty else { return }
        for other in uniqueOthers {
            let canonical = DevicePair.canonical(newNodeId, other, want: .both)
            let entry = PendingDeviceChange(
                a: canonical.pair.a,
                b: canonical.pair.b,
                want: .both,
                waitingFor: [],
                idempotencyKey: ClientID.make(),
                failure: nil,
                fromPhoneOutbox: true
            )
            outbox.removeAll { $0.pair == canonical.pair }
            outbox.append(entry)
        }
        persistAndNotify()
        await processOutbox()
    }

    /// Tile settings: "Unlink from everything" for a computer.
    public func unlinkFromEverything(nodeId: String, linkedNodeIds: [String]) async {
        loadIfNeeded()
        let uniqueLinked = Array(Set(linkedNodeIds.filter { !$0.isEmpty && $0 != nodeId })).sorted()
        guard !uniqueLinked.isEmpty else { return }
        for other in uniqueLinked {
            let canonical = DevicePair.canonical(nodeId, other, want: .none)
            let entry = PendingDeviceChange(
                a: canonical.pair.a,
                b: canonical.pair.b,
                want: .none,
                waitingFor: [],
                idempotencyKey: ClientID.make(),
                failure: nil,
                fromPhoneOutbox: true
            )
            outbox.removeAll { $0.pair == canonical.pair }
            outbox.append(entry)
        }
        persistAndNotify()
        await processOutbox()
    }

    /// Revokes this phone's own paired device credential on `connectionId` (`DELETE /v0/mobile-connector/devices/:deviceId`).
    public func revokeSelf(connectionId: String) async throws {
        let paired = await host.pairedComputers()
        guard let target = paired.first(where: { $0.connectionId == connectionId }),
              let lease = await host.leaseClient(forConnectionId: connectionId) else {
            throw PairingError.unavailable
        }
        defer { Task { await lease.release() } }
        try await lease.client.revokeSelfDevice(target.deviceId)
        await host.didRevokeSelf(connectionId: connectionId)
        await sendPhoneReports(force: true)
    }

    // MARK: Phone self-report (`PUT /v0/mesh/phone`)

    /// Sends `PUT /v0/mesh/phone` to every paired computer on this phone.
    public func sendPhoneReports(force: Bool = false) async {
        let phone = await host.thisPhone()
        guard PhoneIdentity.isValid(phone.phoneId) else { return }
        var paired = await host.pairedComputers()
        guard !paired.isEmpty else { return }

        // Only touch computers known to support linking (`capabilities.meshPairing`).
        // This avoids opening extra transports or issuing `/v0/health` checks on
        // cold launch or against older daemons that don't serve `/v0/mesh/phone`.
        let linkable = paired.filter(\.canLink)
        guard !linkable.isEmpty else { return }

        // Discover nodeId/platform for any link-capable computer that hasn't reported it yet.
        for index in paired.indices where paired[index].canLink && (paired[index].nodeId == nil || (paired[index].platform ?? "").isEmpty) {
            let item = paired[index]
            guard let lease = await host.leaseClient(forConnectionId: item.connectionId) else { continue }
            if let nodes = try? await lease.client.meshNodes() {
                await host.didReadNodes(connectionId: item.connectionId, response: nodes)
                if let selfNode = nodes.nodes.first(where: \.isSelf), let nodeId = selfNode.nodeId, !nodeId.isEmpty {
                    paired[index].nodeId = nodeId
                    paired[index].platform = selfNode.record?.platform ?? paired[index].platform
                    let discoveredName = selfNode.record?.name ?? item.name
                    paired[index].name = discoveredName
                    await host.didDiscoverIdentity(
                        connectionId: item.connectionId,
                        nodeId: nodeId,
                        platform: selfNode.record?.platform,
                        name: selfNode.record?.name
                    )
                }
            }
            await lease.release()
        }

        // Fold duplicate connections to one installation into one by `nodeId`.
        let folded = Self.foldPairedByNodeId(paired)
        let computers: [MeshLinksPhoneComputer] = folded.keys.sorted().prefix(100).compactMap { nodeId in
            guard let item = folded[nodeId] else { return nil }
            let cleanName = PhoneIdentity.sanitizedName(item.name, fallback: nodeId)
            return MeshLinksPhoneComputer(
                nodeId: nodeId,
                deviceId: item.deviceId,
                name: cleanName,
                platform: String((item.platform ?? "").prefix(32))
            )
        }

        let request = MeshPhoneReportRequest(
            phoneId: phone.phoneId,
            name: PhoneIdentity.sanitizedName(phone.name),
            platform: String(phone.platform.prefix(32)),
            computers: computers
        )

        for (nodeId, item) in folded where item.canLink {
            if !force, lastReported[nodeId] == request { continue }
            guard let lease = await host.leaseClient(forConnectionId: item.connectionId) else { continue }
            do {
                _ = try await lease.client.reportMeshPhone(request)
                lastReported[nodeId] = request
            } catch {
                // Best-effort: offline computer or older daemon (404) will be retried on next foreground/connection.
            }
            await lease.release()
        }
    }

    // MARK: Outbox execution

    /// Runs every non-failed entry in the outbox. Coalesces concurrent calls so two
    /// passes never race on the same pair.
    public func processOutbox() async {
        loadIfNeeded()
        if processing {
            needsAnotherPass = true
            return
        }
        processing = true
        defer { processing = false }

        repeat {
            needsAnotherPass = false
            let candidates = outbox.filter { $0.failure == nil }
            for entry in candidates {
                // Re-check it wasn't replaced or cancelled while an earlier entry ran.
                guard let current = outbox.first(where: { $0.pair == entry.pair && $0.idempotencyKey == entry.idempotencyKey && $0.failure == nil }) else {
                    continue
                }
                let outcome = await execute(current)
                // Re-verify the entry wasn't replaced by a newer request while executing.
                guard let index = outbox.firstIndex(where: { $0.pair == current.pair && $0.idempotencyKey == current.idempotencyKey }) else {
                    continue
                }
                switch outcome {
                case .done:
                    outbox.remove(at: index)
                    persistAndNotify()
                case .waiting(let waitingFor):
                    if outbox[index].waitingFor != waitingFor || outbox[index].failure != nil {
                        outbox[index].waitingFor = waitingFor
                        outbox[index].failure = nil
                        persistAndNotify()
                    }
                case .failed(let failure):
                    outbox[index].failure = failure
                    persistAndNotify()
                }
            }
        } while needsAnotherPass
    }

    private enum ExecutionOutcome {
        case done
        case waiting([String])
        case failed(MeshLinkFailure)
    }

    private struct ResolvedClient {
        let nodeId: String
        let connectionId: String
        let lease: DeviceClientLease
        var client: AgentClient { lease.client }
        func release() async { await lease.release() }
    }

    private func resolvedClient(for id: String, in paired: [PairedComputerInfo], folded: [String: PairedComputerInfo]) async -> ResolvedClient? {
        if let info = folded[id], let lease = await host.leaseClient(forConnectionId: info.connectionId) {
            return ResolvedClient(nodeId: id, connectionId: info.connectionId, lease: lease)
        }
        let connId = id.hasPrefix("pending:") ? String(id.dropFirst("pending:".count)) : id
        if let info = paired.first(where: { $0.connectionId == connId }),
           let lease = await host.leaseClient(forConnectionId: info.connectionId) {
            return ResolvedClient(nodeId: info.nodeId ?? id, connectionId: info.connectionId, lease: lease)
        }
        return nil
    }

    private func execute(_ change: PendingDeviceChange) async -> ExecutionOutcome {
        let paired = await host.pairedComputers()
        let folded = Self.foldPairedByNodeId(paired)
        let clientA = await resolvedClient(for: change.a, in: paired, folded: folded)
        let clientB = await resolvedClient(for: change.b, in: paired, folded: folded)

        let outcome: ExecutionOutcome
        // Case 1: Phone holds credentials for both ends.
        if let endA = clientA, let endB = clientB {
            outcome = await executeBothEnds(change, endA: endA, endB: endB)
        } else if let oneEnd = clientA ?? clientB {
            // Case 2: Phone holds credentials for one end (which may have reach over the other).
            outcome = await executeSingleEnd(change, end: oneEnd)
        } else {
            // Neither end is paired with this phone.
            outcome = .failed(MeshLinkFailure(reason: "out_of_reach", message: ""))
        }
        if let clientA { await clientA.release() }
        if let clientB { await clientB.release() }
        return outcome
    }

    private func executeBothEnds(_ change: PendingDeviceChange, endA: ResolvedClient, endB: ResolvedClient) async -> ExecutionOutcome {
        if change.want == .none {
            return await executeUnlinkBothEnds(change, endA: endA, endB: endB)
        }

        // Step 1: Read both ends' current registries.
        let nodesA = await readNodes(endA)
        let nodesB = await readNodes(endB)
        var offline: [String] = []
        if nodesA == nil { offline.append(endA.nodeId) }
        if nodesB == nil { offline.append(endB.nodeId) }
        guard let nodesA, let nodesB else {
            return .waiting(offline)
        }

        let idA = nodesA.nodes.first(where: \.isSelf)?.nodeId ?? endA.nodeId
        let idB = nodesB.nodes.first(where: \.isSelf)?.nodeId ?? endB.nodeId
        let peerBOnA = nodesA.nodes.first { !$0.isSelf && $0.nodeId == idB }
        let peerAOnB = nodesB.nodes.first { !$0.isSelf && $0.nodeId == idA }
        let linked = (peerBOnA != nil && peerAOnB != nil)

        let wantALetsB = (change.want == .both || change.want == .bControlsA)
        let wantBLetsA = (change.want == .both || change.want == .aControlsB)

        if linked {
            let curALetsB = peerBOnA?.peerControlsThis ?? true
            let curBLetsA = peerAOnB?.peerControlsThis ?? true
            if curALetsB == wantALetsB && curBLetsA == wantBLetsA {
                // Already in desired state; clear any stale daemon-side pending if present.
                await cancelDaemonPendingIfAny(pair: DevicePair(idA, idB), current: change.want)
                return .done
            }
        }

        // Step 2: If no link exists yet, pair via existing invitation routes.
        var justPaired = false
        var finalIdA = idA
        var finalIdB = idB
        if !linked {
            switch await pairComputers(endA, endB) {
            case .linked:
                justPaired = true
                // A fresh daemon may have just minted its own nodeId during pairing.
                if let freshA = await readNodes(endA), let selfA = freshA.nodes.first(where: \.isSelf)?.nodeId {
                    finalIdA = selfA
                    await host.didDiscoverIdentity(connectionId: endA.connectionId, nodeId: selfA, platform: freshA.nodes.first(where: \.isSelf)?.record?.platform, name: freshA.nodes.first(where: \.isSelf)?.record?.name)
                }
                if let freshB = await readNodes(endB), let selfB = freshB.nodes.first(where: \.isSelf)?.nodeId {
                    finalIdB = selfB
                    await host.didDiscoverIdentity(connectionId: endB.connectionId, nodeId: selfB, platform: freshB.nodes.first(where: \.isSelf)?.record?.platform, name: freshB.nodes.first(where: \.isSelf)?.record?.name)
                }
            case .offline(let who):
                return .waiting(who)
            case .failed(let failure):
                return .failed(failure)
            }
        }

        // Step 3: Apply control flags on each end that differs from `want`.
        // Newly paired peers default to `peerControlsThis = true` on both ends.
        var aNeedsUpdate = justPaired ? !wantALetsB : ((peerBOnA?.peerControlsThis ?? true) != wantALetsB)
        var bNeedsUpdate = justPaired ? !wantBLetsA : ((peerAOnB?.peerControlsThis ?? true) != wantBLetsA)

        var waiting: [String] = []

        if aNeedsUpdate {
            let req = MeshLinksUpdateRequest(a: finalIdA, b: finalIdB, want: change.want, idempotencyKey: "\(change.idempotencyKey)-a")
            do {
                let res = try await endA.client.updateMeshLinks(req)
                if let failed = res.failed { return .failed(failed) }
                if res.a == .done { aNeedsUpdate = false }
                if res.b == .done { bNeedsUpdate = false }
                if res.a == .pending { waiting.append(finalIdA) }
            } catch let error as MeshPairingError {
                return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
            } catch {
                waiting.append(finalIdA)
            }
        }

        if bNeedsUpdate {
            let req = MeshLinksUpdateRequest(a: finalIdA, b: finalIdB, want: change.want, idempotencyKey: "\(change.idempotencyKey)-b")
            do {
                let res = try await endB.client.updateMeshLinks(req)
                if let failed = res.failed { return .failed(failed) }
                if res.b == .done { bNeedsUpdate = false }
                if res.a == .pending, !waiting.contains(finalIdA), aNeedsUpdate { waiting.append(finalIdA) }
                if res.b == .pending { waiting.append(finalIdB) }
            } catch let error as MeshPairingError {
                return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
            } catch {
                waiting.append(finalIdB)
            }
        }

        // Refresh both ends' registries so the map updates immediately.
        _ = await readNodes(endA)
        _ = await readNodes(endB)
        if justPaired {
            await sendPhoneReports(force: false)
        }

        if !waiting.isEmpty {
            return .waiting(waiting)
        }
        return .done
    }

    private func executeUnlinkBothEnds(_ change: PendingDeviceChange, endA: ResolvedClient, endB: ResolvedClient) async -> ExecutionOutcome {
        var aRemoved = false
        var bRemoved = false
        var waiting: [String] = []

        // Try removing B on A.
        if let nodesA = await readNodes(endA) {
            if nodesA.nodes.contains(where: { !$0.isSelf && $0.nodeId == endB.nodeId }) {
                do {
                    let res = try await endA.client.removeMeshNode(endB.nodeId)
                    aRemoved = res.removed
                    if res.peerForgot { bRemoved = true }
                } catch let error as MeshPairingError {
                    if error.status == 404 || error.reason == "not_found" {
                        aRemoved = true
                    } else {
                        return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
                    }
                } catch {
                    waiting.append(endA.nodeId)
                }
            } else {
                aRemoved = true
            }
        } else {
            waiting.append(endA.nodeId)
        }

        // If B hasn't already forgotten A, remove A on B.
        if !bRemoved {
            if let nodesB = await readNodes(endB) {
                if nodesB.nodes.contains(where: { !$0.isSelf && $0.nodeId == endA.nodeId }) {
                    do {
                        let res = try await endB.client.removeMeshNode(endA.nodeId)
                        bRemoved = res.removed
                        if res.peerForgot { aRemoved = true }
                    } catch let error as MeshPairingError {
                        if error.status == 404 || error.reason == "not_found" {
                            bRemoved = true
                        } else {
                            return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
                        }
                    } catch {
                        waiting.append(endB.nodeId)
                    }
                } else {
                    bRemoved = true
                }
            } else {
                waiting.append(endB.nodeId)
            }
        }

        // Refresh whichever ends are reachable so the map reflects removal right away.
        if aRemoved { _ = await readNodes(endA) }
        if bRemoved { _ = await readNodes(endB) }

        if aRemoved && bRemoved {
            return .done
        }
        var stillWaiting: [String] = []
        if !aRemoved { stillWaiting.append(endA.nodeId) }
        if !bRemoved { stillWaiting.append(endB.nodeId) }
        return .waiting(stillWaiting.isEmpty ? waiting : stillWaiting)
    }

    private func executeSingleEnd(_ change: PendingDeviceChange, end: ResolvedClient) async -> ExecutionOutcome {
        let req = MeshLinksUpdateRequest(a: change.a, b: change.b, want: change.want, idempotencyKey: change.idempotencyKey)
        do {
            let res = try await end.client.updateMeshLinks(req)
            _ = await readNodes(end)
            if let failed = res.failed { return .failed(failed) }
            if res.a == .outOfReach || res.b == .outOfReach {
                return .failed(MeshLinkFailure(reason: "out_of_reach", message: ""))
            }
            // If either end is `.pending`, the daemon itself now owns it durably in `record.links.pending`.
            return .done
        } catch let error as MeshPairingError {
            return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
        } catch {
            return .waiting([end.nodeId])
        }
    }

    private enum PairAttempt {
        case linked
        case offline([String])
        case failed(MeshLinkFailure)
    }

    /// Pairs two computers using the phone's own credentials.
    /// Holds the one-time mesh code only in memory, cancels the invitation on failure,
    /// retries once in the opposite direction on `unreachable` / `listener_unavailable` / `no_address`,
    /// and treats `409 connected` as already linked.
    private func pairComputers(_ first: ResolvedClient, _ second: ResolvedClient) async -> PairAttempt {
        switch await pairOnce(inviter: first, joiner: second) {
        case .linked:
            return .linked
        case .offline(let who):
            return .offline(who)
        case .failed(let failure):
            if ["unreachable", "listener_unavailable", "no_address"].contains(failure.reason) {
                return await pairOnce(inviter: second, joiner: first)
            }
            return .failed(failure)
        }
    }

    private func pairOnce(inviter: ResolvedClient, joiner: ResolvedClient) async -> PairAttempt {
        let created: MeshInvitationCreateResponse
        do {
            created = try await inviter.client.createMeshInvitation()
        } catch let error as MeshPairingError {
            return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
        } catch {
            return .offline([inviter.nodeId])
        }

        let invitationId = created.invitation.invitationId
        // Code lives strictly in this local scope; never logged or stored.
        let oneTimeCode = created.code

        do {
            _ = try await joiner.client.acceptMeshPairing(code: oneTimeCode, deadline: acceptDeadline)
            return .linked
        } catch let error as MeshPairingError {
            // Cancel the open invitation on any failure or lost race.
            _ = try? await inviter.client.cancelMeshInvitation(invitationId)
            if error.reason == "connected" || (error.status == 409 && error.reason == "connected") {
                return .linked
            }
            return .failed(MeshLinkFailure(reason: error.reason ?? error.code ?? "failed", message: error.message ?? ""))
        } catch {
            _ = try? await inviter.client.cancelMeshInvitation(invitationId)
            return .offline([joiner.nodeId])
        }
    }

    private func cancelDaemonPendingIfAny(pair: DevicePair, current: LinkWant) async {
        let paired = await host.pairedComputers()
        let folded = Self.foldPairedByNodeId(paired)
        for nodeId in [pair.a, pair.b] {
            guard let end = await resolvedClient(for: nodeId, in: paired, folded: folded) else { continue }
            if let nodes = await readNodes(end),
               let selfPending = nodes.nodes.first(where: \.isSelf)?.record?.links?.pending,
               selfPending.contains(where: { DevicePair($0.a, $0.b) == pair }) {
                let req = MeshLinksUpdateRequest(a: pair.a, b: pair.b, want: current, idempotencyKey: ClientID.make())
                _ = try? await end.client.updateMeshLinks(req)
                _ = await readNodes(end)
            }
            await end.release()
        }
    }

    private func readNodes(_ end: ResolvedClient) async -> MeshNodeListResponse? {
        do {
            let response = try await end.client.meshNodes()
            await host.didReadNodes(connectionId: end.connectionId, response: response)
            return response
        } catch {
            return nil
        }
    }

    /// Deduplicates paired connections pointing to the same installation (`nodeId`),
    /// preferring a connected entry, then the most recently added.
    static func foldPairedByNodeId(_ paired: [PairedComputerInfo]) -> [String: PairedComputerInfo] {
        var folded: [String: PairedComputerInfo] = [:]
        for item in paired {
            guard let nodeId = item.nodeId, !nodeId.isEmpty else { continue }
            if let existing = folded[nodeId] {
                let newConnected = item.status == .connected
                let oldConnected = existing.status == .connected
                if (newConnected && !oldConnected) || (newConnected == oldConnected && item.addedAt > existing.addedAt) {
                    folded[nodeId] = item
                }
            } else {
                folded[nodeId] = item
            }
        }
        return folded
    }
}
