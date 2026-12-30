import SwiftUI
import iLoaderIOSCore

/// «Nuestras apps»: lo publicado en GitHub, listo para abrir dentro de AppLoader o instalar.
struct CatalogSection: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: ALSpacing.sm) {
            HStack {
                Text("Nuestras apps")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ALColor.textSecondary)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if vm.isCheckingCatalog {
                    ProgressView()
                } else {
                    Button("Buscar cambios") { Task { await vm.refreshCatalog() } }
                        .font(.footnote.weight(.medium))
                }
            }
            .frame(minHeight: ALSpacing.touchMin)
            .padding(.horizontal, ALSpacing.lg)

            VStack(spacing: 0) {
                ForEach(AppCatalog.apps) { app in
                    CatalogRow(app: app, entry: vm.catalog[app.id])
                    Divider()
                }
                CatalogRow(app: AppCatalog.appLoader, entry: vm.catalog[AppCatalog.appLoader.id])
            }
            .padding(.horizontal, ALSpacing.lg)
            .background(ALColor.surface, in: ALShape.card)

            Text(vm.catalogError ?? "Se descargan de GitHub, se comprueban y se firman con tu cuenta de Apple.")
                .font(.footnote)
                .foregroundStyle(vm.catalogError == nil ? ALColor.textSecondary : ALColor.danger)
                .padding(.horizontal, ALSpacing.lg)
        }
        .onAppear { vm.refreshCatalogIfStale() }
        .task(id: vm.isBusy) {
            if !vm.isBusy { await vm.updateCatalogStatus() }
        }
    }
}

private struct CatalogRow: View {
    @EnvironmentObject private var vm: AppViewModel
    let app: CatalogApp
    let entry: CatalogEntry?

    private var inside: ContainerAppRecord? { vm.catalogContainerRecord(app) }

    var body: some View {
        HStack(spacing: ALSpacing.md) {
            if let inside {
                GuestIconView(app: inside, bundleURL: vm.containerBundleURL(for: inside), size: 48)
            } else {
                AppIconView(name: app.name, bundleId: app.bundleId,
                            ipaPath: vm.catalogNativeRecord(app).flatMap { vm.existingIPA($0.ipaLocalPath) }, size: 48)
            }
            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text(app.name)
                    .lineLimit(1)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(entry?.hasUpdate == true ? ALColor.attention : ALColor.textSecondary)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: ALSpacing.sm)
            action
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .font(.subheadline.weight(.semibold))
                .disabled(vm.isBusy)
        }
        .padding(.vertical, ALSpacing.sm)
        .frame(minHeight: ALSpacing.touchMin + ALSpacing.lg)
    }

    private var caption: String {
        guard let entry, let latest = entry.latest else {
            return vm.isCheckingCatalog ? "Buscando…" : app.summary
        }
        if entry.hasUpdate { return "Hay una versión nueva: \(latest.label)" }
        if app.isAppLoader { return "Al día" }
        switch (entry.container, entry.iPhone) {
        case (.notInstalled, .notInstalled): return "\(app.summary) · \(latest.label)"
        case (.custom, _), (_, .custom): return "Tienes una compilación distinta a \(latest.label)"
        case (.notInstalled, _): return "En tu iPhone, al día"
        default: return "Dentro de AppLoader, al día"
        }
    }

    @ViewBuilder
    private var action: some View {
        if let entry, entry.latest != nil {
            if entry.hasUpdate {
                Button("Actualizar") { vm.getCatalogApp(app, for: entry.outdatedPlaces) }
            } else if !app.isAppLoader {
                HStack(spacing: ALSpacing.sm) {
                    if let inside {
                        Button("Abrir") { vm.launchContainerApp(inside) }
                    }
                    CatalogGetMenu(name: app.name, container: entry.container, iPhone: entry.iPhone) {
                        vm.getCatalogApp(app, for: [$0])
                    }
                }
            }
        }
    }
}
