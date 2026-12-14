import Foundation
import HappyWire

/// Holds the latest `/v0/mesh/nodes` report per paired connection and the stable
/// first-seen order of devices so tiles keep their slots ("Nothing jumps").
public actor MeshReportsStore {
    public static let orderFileName = "device-map-order.json"

    private let orderFile: URL?
    private var reports: [String: MeshNodeListResponse] = [:]
    private var seenOrder: [DeviceID] = []
    private var orderLoaded = false
    private var watchers: [UUID: AsyncStream<[String: MeshNodeListResponse]>.Continuation] = [:]

    public init(directory: URL?) {
        self.orderFile = directory?.appendingPathComponent(Self.orderFileName)
    }

    public func currentReports() -> [String: MeshNodeListResponse] { reports }

    public func currentOrder() -> [DeviceID] {
        loadOrderIfNeeded()
        return seenOrder
    }

    /// Records any newly-seen device IDs at the end of `seenOrder` in deterministic order.
    public func recordSeen(_ ids: [DeviceID]) -> [DeviceID] {
        loadOrderIfNeeded()
        var existing = Set(seenOrder)
        var changed = false
        for id in ids where !existing.contains(id) {
            seenOrder.append(id)
            existing.insert(id)
            changed = true
        }
        if changed, let orderFile {
            try? FileManager.default.createDirectory(at: orderFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(seenOrder) {
                try? data.write(to: orderFile, options: .atomic)
            }
        }
        return seenOrder
    }

    public func update(connectionId: String, response: MeshNodeListResponse, force: Bool = false) {
        if !force, let existing = reports[connectionId] {
            if response.version < existing.version { return }
            if response.version == existing.version && existing == response { return }
        }
        reports[connectionId] = response
        notify()
    }

    public func remove(connectionId: String) {
        guard reports.removeValue(forKey: connectionId) != nil else { return }
        notify()
    }

    public func follow() -> AsyncStream<[String: MeshNodeListResponse]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: [String: MeshNodeListResponse].self, bufferingPolicy: .bufferingNewest(1))
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeWatcher(id) }
        }
        continuation.yield(reports)
        return stream
    }

    private func removeWatcher(_ id: UUID) {
        watchers.removeValue(forKey: id)
    }

    private func notify() {
        let snapshot = reports
        for continuation in watchers.values {
            continuation.yield(snapshot)
        }
    }

    private func loadOrderIfNeeded() {
        guard !orderLoaded else { return }
        orderLoaded = true
        guard let orderFile, let data = try? Data(contentsOf: orderFile),
              let saved = try? JSONDecoder().decode([DeviceID].self, from: data) else { return }
        seenOrder = saved
    }
}

/// Complete state handed to `DevicesViewController` on each update.
public struct DeviceMapSnapshot: Equatable, Sendable {
    public var devices: Devices
    public var graph: DeviceGraph?
    public var canLink: Bool

    public init(devices: Devices = Devices(), graph: DeviceGraph? = nil, canLink: Bool = true) {
        self.devices = devices
        self.graph = graph
        self.canLink = canLink
    }
}

/// Combines the active computer's live `DevicesMonitor` (`mesh.updated` + Wake),
/// the phone's other paired computers' registries, and the `DeviceChanges` outbox
/// into a single `DeviceMapSnapshot` stream computed strictly off the main thread.
/// Nothing here polls.
public actor DeviceMapMonitor {
    private let activeConnectionId: String
    private let activeMonitor: DevicesMonitor
    private let activeClient: AgentClient
    private let host: (any DeviceChangesHost)?
    private let changes: DeviceChanges?
    private let reportsStore: MeshReportsStore
    private let fallbackPhone: ThisPhoneInfo

    private var snapshot = DeviceMapSnapshot()
    private var currentDevices = Devices()
    private var currentReports: [String: MeshNodeListResponse] = [:]
    private var currentOutbox: [PendingDeviceChange] = []
    private var currentCanLink = true
    private var lastActiveOfflineIds: Set<String> = []
    private var unreachableConnections: Set<String> = []
    private var continuation: AsyncStream<DeviceMapSnapshot>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var generation = 0

    public init(
        activeConnectionId: String,
        client: AgentClient,
        store: Store,
        host: (any DeviceChangesHost)? = nil,
        changes: DeviceChanges? = nil,
        reportsStore: MeshReportsStore = MeshReportsStore(directory: nil),
        fallbackPhone: ThisPhoneInfo = ThisPhoneInfo(phoneId: "local-phone", name: "iPhone")
    ) {
        self.activeConnectionId = activeConnectionId
        self.activeClient = client
        self.activeMonitor = DevicesMonitor(client: client, store: store)
        self.host = host
        self.changes = changes
        self.reportsStore = reportsStore
        self.fallbackPhone = fallbackPhone
    }

    public func follow() -> AsyncStream<DeviceMapSnapshot> {
        end()
        let gen = generation
        let (stream, continuation) = AsyncStream.makeStream(of: DeviceMapSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.end(gen) }
        }
        self.continuation = continuation
        continuation.yield(snapshot)

        let activeTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.activeMonitor.follow()
            for await devices in stream {
                guard !Task.isCancelled else { return }
                await self.takeActive(devices, generation: gen)
            }
        }
        let reportsTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.reportsStore.follow()
            for await reports in stream {
                guard !Task.isCancelled else { return }
                await self.takeReports(reports, generation: gen)
            }
        }
        let outboxTask = Task { [weak self] in
            guard let self, let changes = self.changes else { return }
            let stream = await changes.followOutbox()
            for await outbox in stream {
                guard !Task.isCancelled else { return }
                await self.takeOutbox(outbox, generation: gen)
            }
        }
        let peersReadTask = Task { [weak self] in
            guard let self else { return }
            await self.readOtherPairedComputersAndCapabilities(generation: gen)
        }
        tasks = [activeTask, reportsTask, outboxTask, peersReadTask]
        return stream
    }

    private func end(_ gen: Int) {
        guard gen == generation else { return }
        end()
    }

    private func end() {
        generation += 1
        for task in tasks { task.cancel() }
        tasks.removeAll()
        continuation?.finish()
        continuation = nil
    }

    public func refresh() async {
        let gen = generation
        await activeMonitor.refresh()
        await readOtherPairedComputersAndCapabilities(generation: gen)
    }

    public func wake(_ nodeId: String) async {
        // Prefer waking via active computer if it lists `nodeId` as offline; else via whichever paired computer can wake it.
        if case .ready(let nodes) = currentDevices.state,
           DevicesMonitor.sleeping(nodeId, in: nodes) {
            await activeMonitor.wake(nodeId)
            return
        }
        if let wakeConnId = snapshot.graph?.computer(nodeId)?.wakeConnectionId,
           let host,
           let lease = await host.leaseClient(forConnectionId: wakeConnId) {
            defer { Task { await lease.release() } }
            _ = try? await lease.client.wakeMeshNode(nodeId)
        }
    }

    public func requestChange(a: String, b: String, want: LinkWant) async {
        guard let changes else { return }
        if let current = snapshot.graph?.computerLinkState(between: a, and: b).current {
            await changes.request(a: a, b: b, want: want, current: current)
        } else {
            await changes.request(a: a, b: b, want: want)
        }
    }

    public func retryChange(a: String, b: String) async {
        await changes?.retry(a: a, b: b)
    }

    public func cancelChange(a: String, b: String) async {
        let current = snapshot.graph?.computerLinkState(between: a, and: b).current
        await changes?.cancel(a: a, b: b, current: current)
    }

    public func unlinkFromEverything(nodeId: String) async {
        guard let changes, let graph = snapshot.graph else { return }
        var linked: [String] = []
        for arrow in graph.arrows {
            if case .computerPair(let a, let b, _, let isLinked, let removable, _) = arrow.kind,
               isLinked && removable {
                if a == nodeId { linked.append(b) }
                else if b == nodeId { linked.append(a) }
            }
        }
        await changes.unlinkFromEverything(nodeId: nodeId, linkedNodeIds: linked)
    }

    public func revokeSelf(connectionId: String) async throws {
        guard let changes else { throw PairingError.unavailable }
        try await changes.revokeSelf(connectionId: connectionId)
    }

    // MARK: Internal updates

    private func takeActive(_ devices: Devices, generation gen: Int) async {
        guard gen == generation else { return }
        currentDevices = devices
        if case .ready(let nodes) = devices.state {
            // Mirror the active computer's live nodes into `reportsStore`.
            let response = MeshNodeListResponse(version: "live-\(UUID().uuidString)", nodes: nodes)
            currentReports[activeConnectionId] = response
            if let selfNode = nodes.first(where: \.isSelf), let nodeId = selfNode.nodeId, !nodeId.isEmpty {
                await host?.didDiscoverIdentity(
                    connectionId: activeConnectionId,
                    nodeId: nodeId,
                    platform: selfNode.record?.platform,
                    name: selfNode.record?.name
                )
            }
            let nowOffline = Set(nodes.compactMap { (!$0.isSelf && !$0.online) ? $0.nodeId : nil })
            let nowOnline = Set(nodes.compactMap { $0.online ? $0.nodeId : nil })
            let newlyOffline = nowOffline.subtracting(lastActiveOfflineIds)
            let cameBack = !lastActiveOfflineIds.intersection(nowOnline).isEmpty
            let waitingReady = !currentOutbox.isEmpty && currentOutbox.contains { entry in
                entry.failure == nil && entry.waitingFor.contains(where: { nowOnline.contains($0) })
            }
            lastActiveOfflineIds = nowOffline
            if !nowOnline.isEmpty, let host {
                let paired = await host.pairedComputers()
                for item in paired where item.connectionId != activeConnectionId {
                    if let nid = item.nodeId, nowOnline.contains(nid) {
                        unreachableConnections.remove(item.connectionId)
                    }
                }
            }
            if !newlyOffline.isEmpty {
                let offlineSet = newlyOffline
                let probeTask = Task<Void, Never> { [weak self] in
                    guard let self else { return }
                    await self.probePeerReachability(nodeIds: offlineSet, generation: gen)
                }
                tasks.append(probeTask)
            }
            if cameBack || waitingReady, let changes {
                Task.detached(priority: .utility) { await changes.connectionChanged() }
            }
        }
        await recompute(generation: gen)
    }

    private func takeReports(_ reports: [String: MeshNodeListResponse], generation gen: Int) async {
        guard gen == generation else { return }
        let activeReport = currentReports[activeConnectionId]
        var next = reports
        if let activeReport {
            next[activeConnectionId] = activeReport
        } else {
            next.removeValue(forKey: activeConnectionId)
        }
        currentReports = next
        unreachableConnections = unreachableConnections.filter { next[$0] != nil }
        await recompute(generation: gen)
    }

    private func probePeerReachability(nodeIds: Set<String>, generation gen: Int) async {
        guard let host else { return }
        let paired = await host.pairedComputers()
        var changed = false
        for item in paired where item.connectionId != activeConnectionId {
            guard gen == generation, !Task.isCancelled else { return }
            guard let nid = item.nodeId, nodeIds.contains(nid) else { continue }
            guard let lease = await host.leaseClient(forConnectionId: item.connectionId) else { continue }
            let nodes = try? await lease.client.meshNodes()
            await lease.release()
            guard gen == generation, !Task.isCancelled else { return }
            if let nodes {
                if unreachableConnections.remove(item.connectionId) != nil { changed = true }
                await reportsStore.update(connectionId: item.connectionId, response: nodes)
            } else {
                if unreachableConnections.insert(item.connectionId).inserted { changed = true }
            }
        }
        if changed {
            await recompute(generation: gen)
        }
    }

    private func takeOutbox(_ outbox: [PendingDeviceChange], generation gen: Int) async {
        guard gen == generation else { return }
        currentOutbox = outbox
        await recompute(generation: gen)
    }

    private func readOtherPairedComputersAndCapabilities(generation gen: Int) async {
        // Check `capabilities.meshPairing` once on the active computer.
        if let supportsPairing = try? await activeClient.servesMeshPairing() {
            if gen == generation, currentCanLink != supportsPairing {
                currentCanLink = supportsPairing
                await recompute(generation: gen)
            }
        }
        guard let host else { return }
        let paired = await host.pairedComputers()
        var reachChanged = false
        for item in paired where item.connectionId != activeConnectionId {
            guard gen == generation, !Task.isCancelled else { return }
            guard let lease = await host.leaseClient(forConnectionId: item.connectionId) else { continue }
            let nodes = try? await lease.client.meshNodes()
            await lease.release()
            guard gen == generation, !Task.isCancelled else { return }
            guard let nodes else {
                if unreachableConnections.insert(item.connectionId).inserted { reachChanged = true }
                continue
            }
            if unreachableConnections.remove(item.connectionId) != nil { reachChanged = true }
            await reportsStore.update(connectionId: item.connectionId, response: nodes)
            if let selfNode = nodes.nodes.first(where: \.isSelf), let nodeId = selfNode.nodeId, !nodeId.isEmpty {
                await host.didDiscoverIdentity(
                    connectionId: item.connectionId,
                    nodeId: nodeId,
                    platform: selfNode.record?.platform,
                    name: selfNode.record?.name
                )
            }
        }
        if reachChanged {
            await recompute(generation: gen)
        }
    }

    private func recompute(generation gen: Int) async {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        guard gen == generation else { return }

        let graph: DeviceGraph?
        switch currentDevices.state {
        case .loading, .unavailable, .failed:
            // If other paired computers already have reports or we're paired with computers, we only
            // render the graph once the active computer's state settles (or shows unavailable/failed).
            graph = nil
        case .ready(let activeNodes):
            let phone = await host?.thisPhone() ?? fallbackPhone
            var paired = await host?.pairedComputers() ?? []
            if paired.isEmpty, let selfNode = activeNodes.first(where: \.isSelf) {
                paired = [
                    PairedComputerInfo(
                        connectionId: activeConnectionId,
                        deviceId: "self",
                        nodeId: selfNode.nodeId,
                        name: selfNode.record?.name ?? selfNode.nodeId ?? "Computer",
                        platform: selfNode.record?.platform,
                        status: .connected,
                        canLink: currentCanLink
                    ),
                ]
            } else {
                // Propagate the active computer's capability flag and live probe reachability.
                for idx in paired.indices {
                    if paired[idx].connectionId == activeConnectionId {
                        paired[idx].canLink = currentCanLink
                    } else if unreachableConnections.contains(paired[idx].connectionId) {
                        paired[idx].status = .retrying
                    }
                }
            }
            let existingOrder = await reportsStore.currentOrder()
            let merged = DeviceGraph.merge(
                thisPhone: phone,
                paired: paired,
                reports: currentReports,
                localPending: currentOutbox,
                seenOrder: existingOrder
            )
            let updatedOrder = await reportsStore.recordSeen(merged.devices.map(\.id))
            if updatedOrder != existingOrder {
                graph = DeviceGraph.merge(
                    thisPhone: phone,
                    paired: paired,
                    reports: currentReports,
                    localPending: currentOutbox,
                    seenOrder: updatedOrder
                )
            } else {
                graph = merged
            }
        }

        let next = DeviceMapSnapshot(devices: currentDevices, graph: graph, canLink: currentCanLink)
        guard next != snapshot else { return }
        snapshot = next
        continuation?.yield(next)
    }
}
