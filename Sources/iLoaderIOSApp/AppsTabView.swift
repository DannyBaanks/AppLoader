import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct AppsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    let switchToInstall: () -> Void
    @State private var showSelfIpaPicker = false

    private var ipaContentTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        if let ipaType = UTType(filenameExtension: "ipa") {
            types.insert(ipaType, at: 0)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        StatusPill(
                            title: vm.loginInfo == nil ? "Sin sesión" : "Apple ID",
                            icon: vm.loginInfo == nil ? "person.crop.circle.badge.xmark" : "checkmark.seal.fill",
                            tint: vm.loginInfo == nil ? .orange : .green
                        )
                        StatusPill(
                            title: vm.pairingSummary == nil ? "Sin pairing" : "Pairing listo",
                            icon: vm.pairingSummary == nil ? "cable.connector.slash" : "iphone.radiowaves.left.and.right",
                            tint: vm.pairingSummary == nil ? .orange : .blue
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                    Button {
                        vm.renewAllNow()
                    } label: {
                        Label("Renovar todas ahora", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.installedApps.isEmpty || vm.isBusy)
                } footer: {
                    if vm.renewalSettings.enabled {
                        Text("Renovación automática activa (umbral: \(vm.renewalSettings.thresholdHours.rawValue) h antes). iOS decide cuándo ejecutar tareas en segundo plano; no hay periodicidad garantizada.")
                    } else {
                        Text("Renovación automática desactivada. Puedes activarla con consentimiento explícito en Ajustes.")
                    }
                }

                Section("Aplicaciones y vencimientos (\(vm.installedApps.count))") {
                    ForEach(vm.installedApps) { app in
                        InstalledAppRow(
                            app: app,
                            autoRenewalGlobalEnabled: vm.renewalSettings.enabled,
                            isBusy: vm.isBusy,
                            onRefresh: { vm.refreshInstalledApp(app) },
                            onToggleAutoRenew: { authorized in
                                vm.setAppAutoRenewAuthorized(bundleId: app.bundleId, authorized: authorized)
                            },
                            onAttachSelfIpa: { showSelfIpaPicker = true }
                        )
                        .swipeActions(edge: .trailing) {
                            if !app.isSelfApp {
                                Button(role: .destructive) {
                                    vm.removeInstalledRecord(app)
                                } label: {
                                    Label("Quitar", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("iLoader")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        switchToInstall()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showSelfIpaPicker,
                allowedContentTypes: ipaContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        vm.attachSelfIPA(from: first)
                    }
                case .failure(let err):
                    vm.errorMessage = err.localizedDescription
                }
            }
        }
    }
}

private struct StatusPill: View {
    let title: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundColor(tint)
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.12), in: Capsule())
    }
}

private struct InstalledAppRow: View {
    let app: InstalledAppRecord
    let autoRenewalGlobalEnabled: Bool
    let isBusy: Bool
    let onRefresh: () -> Void
    let onToggleAutoRenew: (Bool) -> Void
    let onAttachSelfIpa: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(app.isSelfApp ? Color.indigo.opacity(0.18) : Color.accentColor.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: app.isSelfApp ? "arrow.triangle.2.circlepath.circle.fill" : "app.fill")
                            .font(.title3)
                            .foregroundColor(app.isSelfApp ? .indigo : .accentColor)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.appName)
                            .font(.headline)
                            .lineLimit(1)
                        if app.isSelfApp {
                            Text("Esta app")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.15), in: Capsule())
                                .foregroundColor(.indigo)
                        }
                    }
                    Text("\(app.bundleId) · v\(app.version)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(app.isExpired() ? Color.red : (app.remainingDays() <= 2 ? Color.orange : Color.green))
                            .frame(width: 7, height: 7)
                        Text(app.expiryLabel())
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(app.isExpired() ? .red : .primary)
                        if app.expiryIsFromProfile {
                            Text("· Perfil real")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                Button("Renovar") {
                    onRefresh()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)
            }

            if app.isSelfApp && app.ipaLocalPath.isEmpty {
                Button {
                    onAttachSelfIpa()
                } label: {
                    Label("Adjuntar IPA (opcional, respaldo si caduca certificado)", systemImage: "doc.badge.plus")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Toggle(isOn: Binding(
                get: { app.autoRenewAuthorized },
                set: { onToggleAutoRenew($0) }
            )) {
                Text("Autorizar renovación automática")
                    .font(.caption.weight(.medium))
            }
            .tint(.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("Vence: \(Self.dateFormatter.string(from: app.expiresAt))")
                if let last = app.lastAttemptAt {
                    Text("Último intento: \(Self.dateFormatter.string(from: last)) — \(app.lastAttemptResult.displayLabel)")
                        .foregroundColor(app.lastAttemptResult.isFailure ? .red : .secondary)
                } else {
                    Text("Último intento: \(app.lastAttemptResult.displayLabel)")
                }
                if autoRenewalGlobalEnabled && app.autoRenewAuthorized, let next = app.nextCheckAt {
                    Text("Siguiente comprobación: \(Self.dateFormatter.string(from: next))")
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 6)
    }
}
