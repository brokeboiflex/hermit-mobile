#if DEBUG && canImport(UIKit)
import Foundation
import HappyCore
import UIKit

/// Debug-only deterministic `DeviceMapView.DisplayState` fixtures covering every
/// state listed in the design doc ("States the map must draw") for simulator
/// visual verification in light and dark appearance. Never compiled in Release.
enum DeviceMapFixture: String, CaseIterable {
    case loading
    case onlyThisDevice
    case cantLink
    case unreachable
    case unavailable
    case bothWays
    case oneWay
    case notLinkedStrip
    case pending
    case outOfReach
    case failed
    case multiDevice

    static let referenceNow = Date(timeIntervalSince1970: 1_755_400_600)

    private static var thisPhoneTile: DeviceTile {
        DeviceTile(id: .phone("p_this"), kind: .phone(platform: "ios"), name: "iPhone", isThisDevice: true, online: true, inFlow: true, inReach: true)
    }

    private static var studioTile: DeviceTile {
        DeviceTile(
            id: .computer("studio"), kind: .computer(.mac), name: "Studio Mac", isThisDevice: false,
            online: true, since: 1_755_400_000_000, pairedConnectionId: "c-studio",
            inFlow: true, inReach: true, directlyPaired: true, hasRemovableLinks: true
        )
    }

    private static var workshopTile: DeviceTile {
        DeviceTile(
            id: .computer("workshop"), kind: .computer(.windows), name: "Workshop PC", isThisDevice: false,
            online: true, since: 1_755_399_000_000, pairedConnectionId: "c-workshop",
            inFlow: true, inReach: true, directlyPaired: true, hasRemovableLinks: true
        )
    }

    private static var laptopOfflineTile: DeviceTile {
        DeviceTile(
            id: .computer("laptop"), kind: .computer(.linux), name: "Linux Box", isThisDevice: false,
            online: false, since: 1_755_389_800_000, wakeable: true, pairedConnectionId: "c-laptop",
            inFlow: true, inReach: true, directlyPaired: true, hasRemovableLinks: true
        )
    }

    var state: DeviceMapView.DisplayState {
        switch self {
        case .loading:
            return .loading

        case .onlyThisDevice:
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile],
                arrows: [],
                pending: []
            )
            return .ready(graph, canLink: true)

        case .cantLink:
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, Self.studioTile, Self.workshopTile],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .both, linked: true, removable: false, pending: nil)),
                ],
                pending: [],
                anyCanLink: false
            )
            return .ready(graph, canLink: false)

        case .unreachable:
            return .failed(Strings.Devices.failed)

        case .unavailable:
            return .unavailable(Strings.Devices.unavailable)

        case .bothWays:
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, Self.studioTile, Self.workshopTile],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.workshopTile.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .both, linked: true, removable: true, pending: nil)),
                ],
                pending: []
            )
            return .ready(graph, canLink: true)

        case .oneWay:
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, Self.studioTile, Self.workshopTile],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.workshopTile.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .aControlsB, linked: true, removable: true, pending: nil)),
                ],
                pending: []
            )
            return .ready(graph, canLink: true)

        case .notLinkedStrip:
            var outside = Self.laptopOfflineTile
            outside.inFlow = false
            outside.online = true
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, Self.studioTile, Self.workshopTile, outside],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .both, linked: true, removable: true, pending: nil)),
                ],
                pending: []
            )
            return .ready(graph, canLink: true)

        case .pending:
            let pendingChange = PendingDeviceChange(
                a: "laptop", b: "studio", want: .both, waitingFor: ["laptop"], fromPhoneOutbox: true
            )
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, Self.studioTile, Self.laptopOfflineTile],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.laptopOfflineTile.id)),
                    DeviceArrow(kind: .computerPair(a: "laptop", b: "studio", current: .none, linked: false, removable: true, pending: pendingChange)),
                ],
                pending: [pendingChange]
            )
            return .ready(graph, canLink: true)

        case .outOfReach:
            var remote = DeviceTile(
                id: .computer("office"), kind: .computer(.linux), name: "Office Server",
                isThisDevice: false, online: true, since: 1_755_395_000_000,
                inFlow: true, inReach: false, directlyPaired: false, hasRemovableLinks: false
            )
            remote.canLink = true
            var workshopRemote = Self.workshopTile
            workshopRemote.directlyPaired = false
            workshopRemote.pairedConnectionId = nil
            let otherPhone = DeviceTile(
                id: .phone("p_work"), kind: .phone(platform: "android"), name: "Work Pixel",
                isThisDevice: false, online: true, inFlow: true, inReach: false
            )
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, otherPhone, Self.studioTile, workshopRemote, remote],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: otherPhone.id, computerId: remote.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .aControlsB, linked: true, removable: true, pending: nil)),
                    DeviceArrow(kind: .computerPair(a: "office", b: "workshop", current: .aControlsB, linked: true, removable: true, pending: nil)),
                ],
                pending: []
            )
            return .ready(graph, canLink: true)

        case .failed:
            let failedChange = PendingDeviceChange(
                a: "studio", b: "workshop", want: .both, waitingFor: [],
                failure: MeshLinkFailure(reason: "unreachable", message: "Could not reach peer"),
                fromPhoneOutbox: true
            )
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, Self.studioTile, Self.workshopTile],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.workshopTile.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .none, linked: false, removable: true, pending: failedChange)),
                ],
                pending: [failedChange]
            )
            return .ready(graph, canLink: true)

        case .multiDevice:
            let otherPhone = DeviceTile(
                id: .phone("p_tablet"), kind: .phone(platform: "android"), name: "Pixel 9",
                isThisDevice: false, online: true, inFlow: true, inReach: false
            )
            let pendingChange = PendingDeviceChange(
                a: "laptop", b: "workshop", want: .bControlsA, waitingFor: ["laptop"], fromPhoneOutbox: true
            )
            var outside = DeviceTile(
                id: .computer("nas"), kind: .computer(.other), name: "Home NAS",
                isThisDevice: false, online: true, inFlow: false, inReach: true, directlyPaired: true
            )
            outside.pairedConnectionId = "c-nas"
            let graph = DeviceGraph(
                thisDeviceId: Self.thisPhoneTile.id,
                devices: [Self.thisPhoneTile, otherPhone, Self.studioTile, Self.workshopTile, Self.laptopOfflineTile, outside],
                arrows: [
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: Self.thisPhoneTile.id, computerId: Self.workshopTile.id)),
                    DeviceArrow(kind: .phoneToComputer(phoneId: otherPhone.id, computerId: Self.studioTile.id)),
                    DeviceArrow(kind: .computerPair(a: "studio", b: "workshop", current: .both, linked: true, removable: true, pending: nil)),
                    DeviceArrow(kind: .computerPair(a: "laptop", b: "studio", current: .bControlsA, linked: true, removable: true, pending: nil)),
                    DeviceArrow(kind: .computerPair(a: "laptop", b: "workshop", current: .none, linked: false, removable: true, pending: pendingChange)),
                ],
                pending: [pendingChange]
            )
            return .ready(graph, canLink: true)
        }
    }
}

/// Debug-only host page rendering a `DeviceMapFixture` in the real
/// `SettingsPageViewController` shell so simulator light/dark screenshots show
/// the exact production styling, typography, and Core Animation layers.
final class DeviceMapFixtureViewController: SettingsPageViewController {
    private let fixture: DeviceMapFixture
    private let mapView = DeviceMapView()

    init(fixture: DeviceMapFixture) {
        self.fixture = fixture
        super.init(title: Strings.Devices.title)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "devices-fixture:\(fixture.rawValue)"
        mapView.now = { DeviceMapFixture.referenceNow }
        mapView.apply(state: fixture.state)
        mapView.onSelectPair = { [weak self] a, b in
            guard let self, case .ready(let graph, _) = self.fixture.state,
                  let tileA = graph.device(a), let tileB = graph.device(b) else { return }
            let sheet = DevicePairSheetViewController(graph: graph, first: tileA, second: tileB) { _ in }
            let nav = UINavigationController(rootViewController: sheet)
            if let pres = nav.sheetPresentationController {
                pres.detents = [.medium(), .large()]
                pres.prefersGrabberVisible = true
            }
            self.present(nav, animated: true)
        }
        mapView.onOpenTileSettings = { [weak self] tile in
            guard let self, case .ready(let graph, _) = self.fixture.state else { return }
            let sheet = DeviceTileSheetViewController(tile: tile, graph: graph, now: { DeviceMapFixture.referenceNow }) { _ in }
            let nav = UINavigationController(rootViewController: sheet)
            if let pres = nav.sheetPresentationController {
                pres.detents = [.medium(), .large()]
                pres.prefersGrabberVisible = true
            }
            self.present(nav, animated: true)
        }
        pageHeaderView = mapView

        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: nil, action: nil)
        add.accessibilityIdentifier = "devices-add-computer"
        add.accessibilityLabel = Strings.Devices.addComputer
        navigationItem.rightBarButtonItem = add
    }

    override func pageHeaderHeight(forWidth width: CGFloat) -> CGFloat {
        mapView.preferredHeight(forWidth: width)
    }
}
#endif
