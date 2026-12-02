import Foundation

/// Serializa estrictamente todas las operaciones de instalación, firmado y renovación
/// para evitar accesos concurrentes incompatibles a `isideload`, AFC y `installation_proxy`.
actor OperationSerializer {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func runSerialized<T>(_ operation: @Sendable () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isLocked = false
        }
    }
}
