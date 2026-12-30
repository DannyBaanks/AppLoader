import SwiftUI
import UIKit

struct CompanionGuestView: View {
    @ObservedObject var model: CompanionModel
    let id: UUID
    @State private var showsSplash = true

    private var hasProcess: Bool { model.processes[id]?.pid != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller = model.host.controller(for: id) {
                GuestSceneRepresentable(controller: controller).ignoresSafeArea()
            }
            if let error = model.error {
                failure(error)
            } else if showsSplash {
                splash.transition(.opacity)
            }
        }
        .onAppear { if hasProcess { showsSplash = false } }
        .onChange(of: hasProcess) { started in
            // El invitado tarda un momento en dibujar su primer cuadro.
            if started { withAnimation(.easeOut(duration: 0.2).delay(0.4)) { showsSplash = false } }
        }
    }

    private var splash: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if let icon = model.grants[id]?.icon.flatMap(UIImage.init(data:)) {
                IconImage(image: icon, size: 96)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func failure(_ text: String) -> some View {
        VStack(spacing: ALSpacing.lg) {
            Text("No se pudo abrir \(model.grants[id]?.name ?? "la app")").font(.headline)
            Text(text)
                .font(.footnote)
                .foregroundStyle(ALColor.textSecondary)
                .multilineTextAlignment(.center)
            Button("Reintentar") { model.ask(for: id) }.buttonStyle(.borderedProminent)
            Button("Ver mis apps") { model.leave() }
        }
        .padding(ALSpacing.xl)
        .background(ALColor.surface, in: ALShape.card)
        .padding(ALSpacing.xl)
    }
}
