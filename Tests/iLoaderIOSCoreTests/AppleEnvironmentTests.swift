import XCTest
@testable import iLoaderIOSCore

final class AppleEnvironmentTests: XCTestCase {
    func testInitialEnvironmentRejection() {
        let report = """
        ● Failed to log in to Apple ID
        ● GrandSlam error during initial login request
        ● Auth error -29004: This action could not be completed due to possible environment mismatch.
        """
        let message = ErrorTranslator.appleLogin(report)
        XCTAssertTrue(message.contains("Solicitud inicial"))
        XCTAssertTrue(message.contains("-29004"))
        XCTAssertTrue(message.contains("antes de comprobar la contraseña"))
        XCTAssertFalse(message.contains("possible environment mismatch"))
    }

    func testOtherStageDoesNotDiagnoseInitialFailure() {
        let message = ErrorTranslator.appleLogin("proof login: Auth error -29004")
        XCTAssertFalse(message.contains("antes de comprobar"))
    }
}
