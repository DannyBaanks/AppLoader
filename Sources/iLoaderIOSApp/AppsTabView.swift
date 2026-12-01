import SwiftUI
import iLoaderIOSCore

struct AppsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    let switchToInstall: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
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
                }

                if vm.installedApps.isEmpty {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "app.badge.plus")
                                .font(.system(size: 40))
                                .foregroundColor(.accentColor)
                            Text("Aún no has instalado apps")
                                .font(.headline)
                            Text("Importa un archivo .ipa en la pestaña Instalar para firmarlo e instalarlo en tu iPhone sin PC (vía StosVPN/WireGuard).")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                switchToInstall()
                            } label: {
                                Label("Instalar primer IPA", systemImage: "plus.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                } else {
                    Section("Apps firmadas (renovación cada 7 días)") {
                        ForEach(vm.installedApps) { app in
                            InstalledAppRow(app: app) {
                                vm.refreshInstalledApp(app)
                            }
                            .swipeActions(edge: .trailing) {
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
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: 44, height: 44)
                .overlay(
                    Image(systemName: "app.fill")
                        .font(.title3)
                        .foregroundColor(.accentColor)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(app.appName)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(app.bundleId) · v\(app.version)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(app.isExpired() ? Color.red : (app.remainingDays() <= 2 ? Color.orange : Color.green))
                        .frame(width: 7, height: 7)
                    Text(app.expiryLabel())
                        .font(.caption2.weight(.medium))
                        .foregroundColor(app.isExpired() ? .red : .secondary)
                }
            }

            Spacer()

            Button("Refrescar") {
                onRefresh()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}
