import SwiftUI

/// LiveContainer 2.0 ISyCo (idea 25 dic 2026): mini-launchd interno.
/// AppLoader ya gasta 1 firma y hospeda invitados LiveContainer JIT-less y
/// se reinstala/renueva solo; esto agrega la capa de modulos compilados
/// desde codigo: contenedor virtual, permisos acotados, recibos e
/// invoke(id) idempotente (revivir o enfocar, nunca duplicar).
@MainActor
final class MiniLaunchd: ObservableObject {
    struct Module: Identifiable {
        let id: String
        let name: String
        let permissions: [String]
        var alive = false
        var logicalPID: Int? = nil
        var invocations = 0
    }

    @Published private(set) var modules: [Module] = [
        Module(id: "contador", name: "Contador (modulo tonto)", permissions: []),
        Module(id: "ip2pwa", name: "ip2pwa (proceso-PWA, WASM con JIT)", permissions: ["webcontent", "storage.propio", "isybus"]),
        Module(id: "isymusic", name: "ISyMusic (host spike)", permissions: ["audio", "files.music"]),
    ]
    @Published private(set) var receipts: [String] = []
    private var nextPID = 1000

    private func receipt(_ text: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        receipts.insert("\(f.string(from: Date())) \(text)", at: 0)
    }

    /// Idempotente: si ya vive, enfoca; si no, revive. Nunca duplica.
    @discardableResult
    func invoke(_ id: String) -> String {
        guard let i = modules.firstIndex(where: { $0.id == id }) else {
            receipt("DENY invoke \(id): modulo desconocido")
            return "denied"
        }
        modules[i].invocations += 1
        if modules[i].alive {
            receipt("invoke \(id): focus pid=\(modules[i].logicalPID ?? -1)")
            return "focused"
        }
        modules[i].alive = true
        modules[i].logicalPID = nextPID; nextPID += 1
        receipt("invoke \(id): revived pid=\(modules[i].logicalPID ?? -1)")
        return "revived"
    }

    func kill(_ id: String) {
        guard let i = modules.firstIndex(where: { $0.id == id }) else { return }
        receipt("kill \(id) pid=\(modules[i].logicalPID ?? -1)")
        modules[i].alive = false
        modules[i].logicalPID = nil
    }

    /// Fail-closed: permiso no declarado en el manifest = DENY.
    func requestPermission(_ id: String, _ permission: String) -> Bool {
        let ok = modules.first(where: { $0.id == id })?.permissions.contains(permission) ?? false
        receipt("\(ok ? "ALLOW" : "DENY fail-closed") \(id) \(permission)")
        return ok
    }
}

struct ModulesTabView: View {
    @StateObject private var launchd = MiniLaunchd()
    @State private var showISyMusic = false
    @State private var showIp2pwa = false
    @State private var contador = 0

    var body: some View {
        NavigationStack {
            List {
                Section("Modulos (1 firma, muchos mundos)") {
                    ForEach(launchd.modules) { mod in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(mod.name).font(.headline)
                                Spacer()
                                Text(mod.alive ? "vivo pid \(mod.logicalPID ?? -1)" : "dormido")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(mod.alive ? .green : .secondary)
                            }
                            Text("permisos: \(mod.permissions.isEmpty ? "ninguno" : mod.permissions.joined(separator: ", ")) - invokes: \(mod.invocations)")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("Invoke") {
                                    let r = launchd.invoke(mod.id)
                                    if mod.id == "isymusic" && r != "denied" { showISyMusic = true }
                                    if mod.id == "ip2pwa" && r != "denied" { showIp2pwa = true }
                                    if mod.id == "contador" { contador += 1 }
                                }
                                if mod.id == "contador" { Text("n=\(contador)").font(.caption.monospaced()) }
                                Spacer()
                                if mod.alive { Button("Kill", role: .destructive) { launchd.kill(mod.id) } }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section("Recibos") {
                    if launchd.receipts.isEmpty {
                        Text("Sin recibos todavia. Toca Invoke dos veces: la segunda enfoca, no duplica.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(launchd.receipts, id: \.self) { r in
                        Text(r).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Modulos")
            .sheet(isPresented: $showISyMusic) { ISyMusicHostSpikeView() }
            .sheet(isPresented: $showIp2pwa) {
                NavigationStack { Ip2pwaProcessView(logicalPID: launchd.modules.first(where: { $0.id == "ip2pwa" })?.logicalPID ?? -1) }
            }
        }
    }
}
