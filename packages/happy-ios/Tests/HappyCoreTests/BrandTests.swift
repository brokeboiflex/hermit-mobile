import Foundation
import HappyCore
import XCTest

/// Hermit's brand (`Brand`) and what its builds say about Happy's hosted
/// services. The app's three Info.plists turn them off; a bundle without the
/// key, as this test run's is, keeps upstream's behaviour.
final class BrandTests: XCTestCase {
    private let appDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../App")
        .standardizedFileURL

    func testTheVariantsAreNamedAndIdentifiedByTheBrand() {
        XCTAssertEqual(Brand.name, "Hermit")
        XCTAssertEqual(Brand.bundleIdentifier, "bot.hermit.app")
        XCTAssertEqual(AppVariant.allCases.map(\.displayName), ["Hermit (dev)", "Hermit (preview)", "Hermit"])
        XCTAssertEqual(AppVariant.allCases.map(\.bundleIdentifier), ["bot.hermit.app.dev", "bot.hermit.app.preview", "bot.hermit.app"])
    }

    func testEveryVariantOfTheAppLeavesHappysHostedServicesOut() throws {
        for name in ["Info-Development", "Info-Preview", "Info-Production"] {
            let data = try Data(contentsOf: appDirectory.appendingPathComponent("\(name).plist"))
            let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            XCTAssertEqual(info[Brand.hostedServicesKey] as? Bool, false, name)
        }
    }

    /// Nothing is hidden where the key isn't written: the tests and the
    /// harnesses see everything upstream offers.
    func testABundleWithoutTheKeyOffersThem() {
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: Brand.hostedServicesKey))
        XCTAssertTrue(Brand.offersHostedServices())
        XCTAssertEqual(AppVariant.allCases.filter(HappyCloud.isOfferedByDefault), [.development, .preview])
    }

    /// Happy's push relay takes Happy's app ids only, so Hermit's builds
    /// never register with it (`CloudPush.register` answers `.unsupported`).
    func testHappysPushRelayDoesNotTakeHermitsBuilds() {
        for variant in AppVariant.allCases {
            XCTAssertFalse(CloudPushDevice.appIds.contains(variant.bundleIdentifier), variant.rawValue)
        }
    }
}
