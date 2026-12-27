import Foundation
import XCTest
@testable import iLoaderIOSCore

final class AppleLoginTests: XCTestCase {
    private let wrapper = "Error al iniciar sesión en Apple ID: \n● Failed to log in to Apple ID\n│"

    private func failure(_ raw: String) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: ["ok": false, "error": raw])
        do {
            _ = try ApiEnvelope<LoginInfo>.decode(String(decoding: bytes, as: UTF8.self))
            XCTFail("Se aceptó una respuesta de error")
            return ""
        } catch CoreError.backend(let message) {
            return message
        }
    }

    func testReportedAlertAndTruncatedReport() throws {
        for raw in [wrapper, "Error al iniciar sesión en Apple ID: — ● Failed to log in to Apple ID — │"] {
            let text = try failure(raw)
            XCTAssertTrue(text.contains("sin indicar la causa"), text)
            XCTAssertFalse(text.contains("contraseña") || text.contains("Anisette"))
            XCTAssertFalse(text.contains("●") || text.contains("│") || text.contains("Failed"))
            XCTAssertEqual(ErrorTranslator.humanize(raw), text)
        }
    }

    func testLastCauseSurvivesTreeAndDuplicateContext() throws {
        let report = wrapper + """

        ├ /home/test/.cargo/registry/src/isideload/auth.rs:206
        │
        ● GrandSlam error during proof login request
        ├─ GrandSlam error during proof login request
        ╰─ Auth error -12345: do-not-display
        """
        let text = try failure(report)
        XCTAssertTrue(text.contains("contraseña") && text.contains("-12345"), text)
        XCTAssertEqual(text.components(separatedBy: "-12345").count, 2)
        for word in ["do-not-display", "GrandSlam", ".cargo", "│", "●", "╰", "incorrecta"] {
            XCTAssertFalse(text.contains(word), text)
        }
    }

    func testNetworkAndServiceFailuresAreNotDeviceTunnelErrors() throws {
        for (cause, expected) in [
            ("operation timed out", "Internet"),
            ("Caused by: dns error", "Internet"),
            ("HTTP status server error (503 Service Unavailable)", "HTTP 503"),
            ("Received 429 Too Many Requests, no retries left", "Espera"),
            ("HTTP 401 Unauthorized for https://gsa.apple.com/grandslam", "HTTP 401"),
            ("Failed to get anisette data for login\n╰─ HTTP 502 Bad Gateway", "Anisette"),
            ("Failed to connect to provisioning socket", "Anisette"),
            ("No 2FA code provided, aborting", "2FA"),
            ("Trusted device 2FA rejected\n╰─ Auth error -21669: invalid", "nuevo código"),
            ("SMS 2FA code submission failed (code -1234): unexpected", "-1234"),
            ("Auth error -20101: invalid", "correo")
        ] {
            let text = try failure(wrapper + "\n╰─ " + cause)
            XCTAssertTrue(text.contains(expected), text)
            XCTAssertFalse(text.contains("VPN") || text.contains("10.7.0.1"), text)
        }
    }

    func testNoRawDetailsEvenWithoutLoginPrefix() throws {
        let secret = "person@example.invalid password=hidden 123456 token=private /home/test/key.pem"
        for prefix in ["", wrapper, "Error creando DeveloperSession:", "No se pudo obtener el equipo Developer:"] {
            let text = try failure(prefix + " " + secret)
            XCTAssertFalse(text.isEmpty)
            for word in secret.split(separator: " ") { XCTAssertFalse(text.contains(word), text) }
        }
        XCTAssertTrue(try failure("Error creando DeveloperSession: HTTP 503").contains("Developer"))
        XCTAssertTrue(try failure("No se pudo obtener el equipo Developer: Developer error 1100: hidden").contains("1100"))
    }

    func testServerValidationDoesNotEchoInput() throws {
        for url in ["ftp://example.invalid", "https://me:secret@example.invalid", "example.invalid/?token=secret"] {
            XCTAssertThrowsError(try Validators.normalizeAnisetteURL(url)) { error in
                XCTAssertFalse(error.localizedDescription.contains("secret"))
            }
        }
        XCTAssertEqual(try Validators.normalizeAnisetteURL("  HTTP://localhost:6969/ani/// "), "http://localhost:6969/ani")
    }

    func testAppleRejectsInitialRequestBeforePassword() throws {
        let cause = "\n● Auth error -20970: Your account information was entered incorrectly."
        let message = try failure(wrapper + "\n● GrandSlam error during initial login request" + cause)
        XCTAssertTrue(message.contains("Apple -20970") && message.contains("antes de comprobar"))
        XCTAssertFalse(message.contains("incorrectly"))
        let other = try failure(wrapper + "\n● GrandSlam error during proof login request" + cause)
        XCTAssertFalse(other.contains("antes de comprobar"))
    }

    func testDeepestCodeAndChallenge() throws {
        let nested = wrapper + "\n● HTTP 502\n├─ HTTP status client error (429 Too Many Requests) for url (https://example.invalid/?id=123456)"
        let message = try failure(nested)
        XCTAssertTrue(message.contains("HTTP 429") && message.contains("Espera"))
        XCTAssertFalse(message.contains("502") || message.contains("123456"))
        XCTAssertTrue(try failure("Additional authentication required: opaque").contains("paso adicional"))
        XCTAssertTrue(try failure("Cannot submit code without knowing which method to use").contains("método"))
        let token = try failure(wrapper + "\n╰─ Auth error 123456: synthetic")
        XCTAssertFalse(token.contains("123456"))
    }

    func testSimulatedLoginAndSession() throws {
        let email = try Validators.validateEmail("  TEST@example.invalid ")
        let server = try Validators.normalizeAnisetteURL("mac-ani.jkcoxson.com/")
        XCTAssertEqual(server, AnisettePreset.defaults[0].url)
        XCTAssertEqual(try Validators.sanitizeTwoFactorCode("123-456"), "123456")
        let response = #"{"ok":true,"data":{"email":"test@example.invalid","teamId":"TEST","teamName":"Demo"}}"#
        let info = try ApiEnvelope<LoginInfo>.decode(response)
        XCTAssertEqual(info.email, email)
        XCTAssertEqual(info.teamId, "TEST")
        XCTAssertEqual(try ApiEnvelope<LoginInfo>.decodeOptional(response), info)
        XCTAssertNil(try ApiEnvelope<LoginInfo>.decodeOptional(#"{"ok":true}"#))
    }
}
