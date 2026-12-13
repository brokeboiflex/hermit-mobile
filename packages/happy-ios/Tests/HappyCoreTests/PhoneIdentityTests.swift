import Foundation
import XCTest
@testable import HappyCore

final class PhoneIdentityTests: XCTestCase {
    func testGeneratesOnceAndReusesPersistedPhoneId() throws {
        let store = InMemoryKeychainBackend()
        let first = PhoneIdentity(backend: store)
        let second = PhoneIdentity(backend: store)

        let id1 = try first.read()
        let id2 = try first.read()
        let id3 = try second.read()

        XCTAssertTrue(PhoneIdentity.isValid(id1))
        XCTAssertEqual(id1, id2)
        XCTAssertEqual(id1, id3)
    }

    func testValidationAndNameSanitization() {
        XCTAssertTrue(PhoneIdentity.isValid("p_abc-123"))
        XCTAssertFalse(PhoneIdentity.isValid(""))
        XCTAssertFalse(PhoneIdentity.isValid("bad\nnewline"))
        XCTAssertFalse(PhoneIdentity.isValid(String(repeating: "a", count: 129)))

        XCTAssertEqual(PhoneIdentity.sanitizedName("  Alex's\n iPhone  "), "Alex's iPhone")
        XCTAssertEqual(PhoneIdentity.sanitizedName("   ", fallback: "iPhone"), "iPhone")
        XCTAssertEqual(PhoneIdentity.sanitizedName(String(repeating: "x", count: 150)).count, 128)
    }
}
