import Foundation
import SwiftUI

@main
struct GuestProbeApp: App {
    var body: some Scene {
        WindowGroup {
            GuestProbeView()
        }
    }
}

struct GuestProbeView: View {
    @State private var fileCounter: Int = 0
    @State private var defaultsCounter: Int = 0
    @State private var lastSaved: String = "—"

    private var counterFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("guest_probe_counter.txt")
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Identidad del proceso invitado") {
                    LabeledContent("App", value: "GuestProbe (AppLoader LC-05/08/09)")
                    LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "nil")
                        .font(.caption)
                    LabeledContent("PID", value: "\(getpid())")
                        .font(.caption.monospacedDigit())
                    LabeledContent("HOME", value: NSHomeDirectory())
                        .font(.caption2)
                }

                Section("Persistencia de datos (LC-08 / LC-09)") {
                    LabeledContent("Contador archivo (Documents)", value: "\(fileCounter)")
                        .font(.headline.monospacedDigit())
                    LabeledContent("Contador UserDefaults", value: "\(defaultsCounter)")
                        .font(.headline.monospacedDigit())
                    LabeledContent("Último guardado", value: lastSaved)
                        .font(.caption)

                    Button {
                        incrementAndPersist()
                    } label: {
                        Label("Incrementar y guardar estado", systemImage: "plus.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Button(role: .destructive) {
                        resetCounters()
                    } label: {
                        Label("Reiniciar contadores", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .navigationTitle("GuestProbe")
            .onAppear(perform: loadCounters)
        }
    }

    private func loadCounters() {
        defaultsCounter = UserDefaults.standard.integer(forKey: "guest_probe_counter")
        if let raw = try? String(contentsOf: counterFileURL, encoding: .utf8),
           let parsed = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
            fileCounter = parsed
        } else {
            fileCounter = 0
        }
        lastSaved = UserDefaults.standard.string(forKey: "guest_probe_last_saved") ?? "—"
    }

    private func incrementAndPersist() {
        fileCounter += 1
        defaultsCounter += 1
        let nowStr = ISO8601DateFormatter().string(from: Date())
        lastSaved = nowStr
        try? "\(fileCounter)\n".write(to: counterFileURL, atomically: true, encoding: .utf8)
        UserDefaults.standard.set(defaultsCounter, forKey: "guest_probe_counter")
        UserDefaults.standard.set(nowStr, forKey: "guest_probe_last_saved")
        UserDefaults.standard.synchronize()
    }

    private func resetCounters() {
        fileCounter = 0
        defaultsCounter = 0
        lastSaved = "—"
        try? FileManager.default.removeItem(at: counterFileURL)
        UserDefaults.standard.removeObject(forKey: "guest_probe_counter")
        UserDefaults.standard.removeObject(forKey: "guest_probe_last_saved")
        UserDefaults.standard.synchronize()
    }
}
