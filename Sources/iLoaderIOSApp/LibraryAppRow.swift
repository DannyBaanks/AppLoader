import SwiftUI
import iLoaderIOSCore

struct LibraryAppRow: View {
    @EnvironmentObject private var vm: AppViewModel
    let app: SourceApp
    let source: LibrarySource

    private var inside: ContainerAppRecord? { vm.libraryContainerRecord(app) }

    var body: some View {
        let entry = vm.libraryEntry(app, in: source)
        HStack(spacing: ALSpacing.md) {
            RemoteIconView(name: app.name, url: app.iconURL)
            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if !app.summary.isEmpty {
                    Text(app.summary)
                        .font(.caption)
                        .foregroundStyle(ALColor.textSecondary)
                        .lineLimit(2)
                }
                Text(details)
                    .font(.caption2)
                    .foregroundStyle(ALColor.textSecondary)
                    .lineLimit(2)
                if let state = state(entry) {
                    Text(state)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(entry.hasUpdate ? ALColor.attention : ALColor.textSecondary)
                }
                if app.sha256 == nil {
                    Text("No publica huella: solo comprobamos que sea la app que dice la lista.")
                        .font(.caption2)
                        .foregroundStyle(ALColor.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: ALSpacing.sm)
            action(entry)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .font(.subheadline.weight(.semibold))
                .disabled(vm.isBusy)
        }
        .padding(.vertical, ALSpacing.xs)
    }

    private var details: String {
        var parts = [app.developer, app.version]
        if app.sizeBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(app.sizeBytes), countStyle: .file))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func state(_ entry: CatalogEntry) -> String? {
        if entry.hasUpdate { return "Hay una versión nueva" }
        switch (entry.container, entry.iPhone) {
        case (.notInstalled, .notInstalled): return nil
        case (.custom, _), (_, .custom): return "Ya la tienes, de otro origen"
        case (.notInstalled, _): return "En tu iPhone, al día"
        default: return "Dentro de AppLoader, al día"
        }
    }

    @ViewBuilder
    private func action(_ entry: CatalogEntry) -> some View {
        if entry.hasUpdate {
            Button("Actualizar") { vm.getLibraryApp(app, from: source, for: entry.outdatedPlaces) }
        } else {
            VStack(spacing: ALSpacing.sm) {
                if let inside {
                    Button("Abrir") { vm.launchContainerApp(inside) }
                }
                CatalogGetMenu(name: app.name, container: entry.container, iPhone: entry.iPhone) {
                    vm.getLibraryApp(app, from: source, for: [$0])
                }
            }
        }
    }
}
