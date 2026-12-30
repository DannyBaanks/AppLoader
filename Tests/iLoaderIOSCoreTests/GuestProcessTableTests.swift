import XCTest
@testable import iLoaderIOSCore

final class GuestProcessTableTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()

    func testInvokeIsIdempotentWhileStartingAndRunning() {
        var table = GuestProcessTable()
        guard case .started(let first) = table.invoke(a, isAlive: { _ in true }) else { return XCTFail("debía arrancar") }
        // Dos toques antes de que iOS entregue el PID no crean dos procesos.
        XCTAssertEqual(table.invoke(a, isAlive: { _ in false }).entry.launch, first.launch)
        XCTAssertTrue(table.didStart(a, launch: first.launch, pid: 41))
        guard case .reused(let again) = table.invoke(a, isAlive: { $0 == 41 }) else { return XCTFail("debía reutilizar") }
        XCTAssertEqual(again.launch, first.launch)
        XCTAssertEqual(again.pid, 41)
        XCTAssertEqual(table.guests, [a])
    }

    func testDeadProcessIsReplacedAndItsLateEventsAreIgnored() {
        var table = GuestProcessTable()
        let old = table.invoke(a, isAlive: { _ in true }).entry
        table.didStart(a, launch: old.launch, pid: 41)
        XCTAssertEqual(table.dead(isAlive: { _ in false }), [a])
        guard case .started(let new) = table.invoke(a, isAlive: { _ in false }) else { return XCTFail("debía arrancar") }
        XCTAssertNotEqual(new.launch, old.launch)
        XCTAssertNil(table.didEnd(a, launch: old.launch))
        XCTAssertFalse(table.didStart(a, launch: old.launch, pid: 41))
        XCTAssertNil(table[a]?.pid)
        XCTAssertNotNil(table.didEnd(a, launch: new.launch))
        XCTAssertTrue(table.guests.isEmpty)
    }

    func testSurplusClosesLeastRecentlyUsedButNeverTheVisibleOne() {
        var table = GuestProcessTable()
        for guest in [a, b, c, a] { _ = table.invoke(guest, isAlive: { _ in true }) }
        XCTAssertEqual(table.surplus(limit: 3, visible: a), [])
        XCTAssertEqual(table.surplus(limit: 2, visible: a), [b])
        XCTAssertEqual(table.surplus(limit: 2, visible: b), [c])
        XCTAssertEqual(table.surplus(limit: 0, visible: a), [b, c])
    }

    func testClonesKeepTheirIdentity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clones_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppLibraryStore(directory: dir)
        func record(_ folder: String, _ version: String, group: Int) -> ContainerAppRecord {
            ContainerAppRecord(bundleId: "dev.isyco.demo", appName: "Demo", version: version,
                               bundleFolderName: folder, keychainGroupId: group)
        }
        let clone = record("dev.isyco.demo.clone2.app", "1", group: 2)
        // Solo existe el clon: importar el IPA original no debe tomarlo como destino.
        XCTAssertNil(ContainerSlotAllocator.importTarget(bundleId: "dev.isyco.demo", in: [clone]))
        _ = try store.upsertContainerApp(record("dev.isyco.demo.app", "1", group: 1))
        _ = try store.upsertContainerApp(clone)
        let state = try store.upsertContainerApp(record("dev.isyco.demo.app", "2", group: 1))
        XCTAssertEqual(state.containerApps.count, 2)
        XCTAssertEqual(state.containerApps.first { $0.bundleFolderName == clone.bundleFolderName }?.dataUUID, clone.dataUUID)
        XCTAssertEqual(ContainerSlotAllocator.importTarget(bundleId: "dev.isyco.demo", in: state.containerApps)?.version, "2")
    }

    func testJournalFromPreviousVersionStillLoads() throws {
        let old = #"{"operationKind":"container_import","targetBundleId":"x","targetName":"X","modality":"container","stage":"auth","startedAt":0}"#
        let entry = try JSONDecoder().decode(OperationJournalEntry.self, from: Data(old.utf8))
        XCTAssertNil(entry.targetFolderName)
    }
}
