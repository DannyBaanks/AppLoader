import SwiftUI
import iLoaderIOSCore

/// Guía deslizable para poner en Inicio el icono de una app contenida.
/// Cada página muestra lo que se verá en el iPhone y el botón que toca en ese momento.
struct GuestShortcutGuide: View {
    let app: ContainerAppRecord
    let bundleURL: URL
    let profile: Data

    @StateObject private var installer = GuestShortcutInstaller()
    @State private var step: Step = .intro
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Step: Int, CaseIterable { case intro, allow, find, install, done }

    /// La app del sistema se llama «Ajustes» en España y «Configuración» en Latinoamérica.
    static let settingsName = Locale.preferredLanguages.first == "es-ES" ? "Ajustes" : "Configuración"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $step) {
                    ForEach(Step.allCases, id: \.self) { item in
                        page(item).tag(item)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))

                Button(action: advance) {
                    Text(buttonTitle)
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 50 - ALSpacing.md)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, ALSpacing.xl)
                .padding(.vertical, ALSpacing.lg)
            }
            .background(ALColor.canvas.ignoresSafeArea())
            .navigationTitle("Agregar a Inicio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .fullScreenCover(item: $installer.page, onDismiss: {
            installer.stop()
            if installer.delivered { go(to: .find) }
        }) { page in
            GuestProfileBrowser(url: page.id).ignoresSafeArea()
        }
        .onChange(of: scenePhase) { phase in
            // El aviso «Perfil descargado» deja la app inactiva un momento; al cerrarlo, Safari ya terminó.
            if phase == .active, installer.delivered { installer.page = nil }
        }
    }

    // MARK: - Pasos

    private var buttonTitle: String {
        switch step {
        case .intro: return "Empezar"
        case .allow: return "Descargar el icono"
        case .find, .install: return "Abrir \(Self.settingsName)"
        case .done: return "Listo"
        }
    }

    private func advance() {
        switch step {
        case .intro: go(to: .allow)
        case .allow: installer.start(profile: profile)
        case .find, .install: openSettings()
        case .done: dismiss()
        }
    }

    private func go(to next: Step) {
        withAnimation(ALMotion.easeOut(reduceMotion: reduceMotion)) { step = next }
    }

    private func openSettings() {
        go(to: .install)
        guard let root = URL(string: "App-prefs:"), let own = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(root) { opened in
            if !opened { UIApplication.shared.open(own) }
        }
    }

    // MARK: - Páginas

    private func page(_ item: Step) -> some View {
        ScrollView {
            VStack(spacing: ALSpacing.xl) {
                GuidePhone { drawing(item) }
                    .accessibilityHidden(true)
                VStack(spacing: ALSpacing.sm) {
                    Text(title(item))
                        .font(.title2.weight(.bold))
                    Text(detail(item))
                        .font(.body)
                        .foregroundStyle(ALColor.textSecondary)
                    if item == .allow, let error = installer.error {
                        Text(error).font(.footnote).foregroundStyle(ALColor.danger)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, ALSpacing.xl)
            .padding(.top, ALSpacing.lg)
            .padding(.bottom, ALSpacing.xl * 2)
            .frame(maxWidth: .infinity)
        }
    }

    private func title(_ item: Step) -> String {
        switch item {
        case .intro: return "\(app.appName) con su propio icono"
        case .allow: return "1. Toca Permitir"
        case .find: return "2. Busca Perfil descargado"
        case .install: return "3. Toca Instalar"
        case .done: return "¡Listo! Ya está en tu inicio"
        }
    }

    private func detail(_ item: Step) -> String {
        switch item {
        case .intro:
            return "Son tres pasos y solo se hace una vez. Tu iPhone lo guarda como un perfil que trae nada más el icono y el acceso a la app."
        case .allow:
            return "Al descargar el icono, tu iPhone pregunta si permites el perfil de configuración."
        case .find:
            return "Abre \(Self.settingsName). Está arriba, debajo de tu nombre. Si pasan 8 minutos se borra, y solo tienes que descargarlo otra vez."
        case .install:
            return "Está arriba a la derecha. Escribe el código de tu iPhone y vuelve a tocar Instalar. Dirá «No firmado» porque lo creó AppLoader aquí mismo."
        case .done:
            return "Toca el icono y se abre directo. El icono de AppLoader sigue abriendo tu biblioteca, y la app se queda abierta detrás."
        }
    }

    @ViewBuilder
    private func drawing(_ item: Step) -> some View {
        switch item {
        case .intro, .done:
            homeScreen
        case .allow:
            VStack(spacing: 0) {
                Text("Este sitio web está intentando descargar un perfil de configuración. ¿Quieres permitirlo?")
                    .font(.system(size: 11, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .padding(ALSpacing.md)
                Divider()
                HStack(spacing: 0) {
                    Text("Ignorar").frame(maxWidth: .infinity)
                    Divider()
                    Text("Permitir").fontWeight(.semibold).frame(maxWidth: .infinity).guideTarget()
                }
                .font(.system(size: 12))
                .foregroundStyle(ALColor.accent)
                .frame(height: 34)
            }
            .background(ALColor.surface, in: ALShape.card)
            .padding(.horizontal, ALSpacing.lg)
            .frame(maxHeight: .infinity)
        case .find:
            VStack(alignment: .leading, spacing: ALSpacing.md) {
                Text(Self.settingsName).font(.system(size: 20, weight: .bold))
                GuideRow {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 24)).foregroundStyle(ALColor.textSecondary)
                    Text("Tu nombre")
                }
                GuideRow {
                    Text("Perfil descargado")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(ALColor.textSecondary)
                }
                .guideTarget()
                ForEach(["wifi", "dot.radiowaves.left.and.right"], id: \.self) { symbol in
                    GuideRow {
                        Image(systemName: symbol).foregroundStyle(ALColor.textSecondary)
                        Capsule().fill(ALColor.separator).frame(width: 70, height: 6)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(ALSpacing.md)
        case .install:
            VStack(spacing: ALSpacing.md) {
                HStack {
                    Text("Cancelar")
                    Spacer()
                    Text("Instalar").fontWeight(.semibold).padding(.horizontal, ALSpacing.sm).padding(.vertical, ALSpacing.xs).guideTarget()
                }
                .font(.system(size: 12))
                .foregroundStyle(ALColor.accent)
                Text("Instalar perfil").font(.system(size: 14, weight: .bold))
                GuideRow {
                    GuestIconView(app: app, bundleURL: bundleURL, size: 28)
                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                        Text("\(app.appName) · AppLoader").lineLimit(1)
                        Text("No firmado").font(.system(size: 9)).foregroundStyle(ALColor.danger)
                    }
                }
                HStack(spacing: ALSpacing.md) {
                    ForEach(0..<6, id: \.self) { _ in
                        Circle().strokeBorder(ALColor.textSecondary).frame(width: 9, height: 9)
                    }
                }
                .padding(.top, ALSpacing.lg)
                Text("Código de tu iPhone").font(.system(size: 10)).foregroundStyle(ALColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(ALSpacing.md)
        }
    }

    private var homeScreen: some View {
        VStack(spacing: ALSpacing.lg) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: ALSpacing.lg) {
                ForEach(0..<9, id: \.self) { slot in
                    if slot == 4 {
                        VStack(spacing: ALSpacing.xs) {
                            GuestIconView(app: app, bundleURL: bundleURL, size: 48).guideTarget(radius: 14)
                            Text(app.appName).font(.system(size: 9)).lineLimit(1)
                        }
                    } else {
                        VStack(spacing: ALSpacing.xs) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(ALColor.separator).frame(width: 48, height: 48)
                            Capsule().fill(ALColor.separator).frame(width: 28, height: 5)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(ALSpacing.md)
        .padding(.top, ALSpacing.sm)
    }
}

// MARK: - Piezas del dibujo

private struct GuidePhone<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(width: 216, height: 270)
            .background(ALColor.surfaceMuted)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(ALColor.separator, lineWidth: 4))
            .dynamicTypeSize(.large)
    }
}

private struct GuideRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: ALSpacing.sm) { content() }
            .font(.system(size: 12))
            .padding(.horizontal, ALSpacing.md)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background(ALColor.surface, in: ALShape.control)
    }
}

private extension View {
    /// Aro que marca dónde se toca.
    func guideTarget(radius: CGFloat = ALRadius.control) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(ALColor.attention, lineWidth: 3)
                .padding(-3)
        )
    }
}
