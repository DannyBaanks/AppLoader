import CryptoKit
import Foundation

enum FileFingerprint {
    static func sha256(of url: URL) async -> String? {
        await Task.detached(priority: .utility) {
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            var hash = SHA256()
            do {
                // Sin este `autoreleasepool`, un `.ipa` grande se queda entero en memoria.
                while try autoreleasepool(invoking: {
                    guard let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                    hash.update(data: chunk)
                    return true
                }) {}
            } catch { return nil }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}
