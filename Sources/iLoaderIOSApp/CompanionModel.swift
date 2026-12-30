import Foundation
import UIKit
import iLoaderIOSCore

/// Lo que hace AppLoader 2: abrir las apps que AppLoader le presta y mantenerlas vivas.
/// No firma, no instala y no conoce la cuenta de Apple.
@MainActor
final class CompanionModel: ObservableObject {
    @Published private(set) var grants: [UUID: GuestGrant] = [:]
    @Published private(set) var processes = GuestProcessTable()
    @Published private(set) var active: UUID?
    @Published var error: String?
    let host = GuestHost()

    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("prestamos.json")

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([GuestGrant].self, from: data) {
            grants = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        }
    }

    var sorted: [GuestGrant] { grants.values.sorted { $0.name.localizedCompare($1.name) == .orderedAscending } }

    func isOpen(_ id: UUID) -> Bool { processes[id]?.pid.map(GuestHost.isAlive) ?? false }

    func open(_ url: URL) {
        guard let (id, grant) = Companion.parse(url) else { return }
        if let grant {
            grants[id] = grant
            save()
            launch(grant)
        } else {
            open(id)
        }
    }

    func open(_ id: UUID) {
        error = nil
        if isOpen(id) {
            _ = processes.invoke(id, isAlive: GuestHost.isAlive)
            active = id
        } else if let grant = grants[id], isValid(grant), !GuestBeacon.isOpen(id, in: .appLoader) {
            launch(grant)
        } else {
            ask(for: id)
        }
    }

    /// AppLoader cierra la app si la tenía abierta y devuelve un permiso nuevo.
    func ask(for id: UUID) {
        error = nil
        Task {
            for _ in 0..<20 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if !(await UIApplication.shared.open(GuestShortcut.url(for: id))) {
                error = "AppLoader no está instalada. Las apps contenidas viven en ella."
            }
        }
    }

    func close(_ id: UUID) {
        let entry = processes[id]
        if let entry { processes.didEnd(id, launch: entry.launch) }
        if active == id { active = nil }
        host.close(id, pid: entry?.pid)
    }

    func leave() {
        active = nil
        error = nil
    }

    func forgetDead() {
        processes.dead(isAlive: GuestHost.isAlive).forEach(close)
    }

    private func isValid(_ grant: GuestGrant) -> Bool {
        grant.paths.count == 2 && grant.permits.count == 2
            && zip(grant.permits, grant.paths).allSatisfy { GuestPermit.activate($0, folder: $1) }
    }

    private func launch(_ grant: GuestGrant) {
        let id = grant.id
        error = nil
        guard isValid(grant) else {
            active = id
            error = "iOS no dejó que \(Companion.name) usara sus archivos."
            return
        }
        if host.isClosing(id) {
            Task {
                await host.waitForExit(id)
                launch(grant)
            }
            return
        }
        let invocation = processes.invoke(id, isAlive: GuestHost.isAlive)
        if case .started(let entry) = invocation {
            host.close(id, pid: nil)
            host.prepare(
                id, folder: grant.folder, lcHomePath: grant.home,
                bundlePath: grant.paths[0], dataPath: grant.paths[1], permits: grant.permits
            ) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event, id: id, launch: entry.launch) }
            }
            processes.surplus(limit: GuestHost.limit, visible: id).forEach(close)
        }
        active = id
    }

    private func handle(_ event: GuestSceneEvent, id: UUID, launch: UUID) {
        switch event {
        case .started(let pid, _):
            if processes.didStart(id, launch: launch, pid: pid) { GuestBeacon.publish(id, pid: pid, in: .companion) }
        case .error(let message):
            guard processes[id]?.launch == launch else { return }
            let wasVisible = active == id
            close(id)
            if wasVisible {
                active = id
                error = message
            }
        case .exited:
            if processes[id]?.launch == launch { close(id) }
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(grants.values)).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
