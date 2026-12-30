import Foundation

/// Avanza de uno en uno por ciento: iOS informa cada bloque recibido, miles de veces en un `.ipa` grande.
final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let expectedBytes: Int64
    private let report: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var lastPercent = 0
    private var observation: NSKeyValueObservation?

    init(expectedBytes: Int64, report: @escaping @Sendable (Double) -> Void) {
        self.expectedBytes = expectedBytes
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived) { [weak self] task, _ in self?.update(task) }
    }

    private func update(_ task: URLSessionTask) {
        // Sin tamaño en la respuesta se usa el que declaró la lista.
        let total = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : expectedBytes
        guard total > 0 else { return }
        let percent = Int(min(1, Double(task.countOfBytesReceived) / Double(total)) * 100)
        let changed = lock.withLock {
            guard percent > lastPercent else { return false }
            lastPercent = percent
            return true
        }
        if changed { report(Double(percent) / 100) }
    }
}
