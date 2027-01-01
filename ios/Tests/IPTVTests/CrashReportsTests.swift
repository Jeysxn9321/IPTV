import XCTest
@testable import IPTV

final class CrashReportsTests: XCTestCase {
    func testAddressesAreTakenOut() {
        let json = #"{"message":"bad http:\/\/h.test:80\/live\/u\/p\/5.ts here","other":"https://h.test/x?password=p","code":5}"#
        let clean = CrashReports.scrub(json)
        XCTAssertEqual(clean, #"{"message":"bad [address] here","other":"[address]","code":5}"#)
    }

    func testTheHeaderIsThereWithNoReport() {
        XCTAssertTrue(CrashReports.combined().contains("iOS "))
    }
}
