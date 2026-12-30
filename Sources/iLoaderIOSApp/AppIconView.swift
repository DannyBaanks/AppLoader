import SwiftUI
import UIKit

/// Icono de una app a partir de su `.ipa`; si no trae, el arte que incluye AppLoader, y al final sus iniciales.
struct AppIconView: View {
    let name: String
    let bundleId: String
    let ipaPath: String?
    var size: CGFloat = 40

    @State private var icon: UIImage?
    @State private var isLoading = true

    var body: some View {
        Group {
            if let image = icon ?? GuestIcon.ownArt(for: bundleId) {
                IconImage(image: image, size: size)
            } else if isLoading && ipaPath != nil {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(ALColor.surfaceMuted)
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            } else {
                ALAppInitialsIcon(name: name, size: size)
            }
        }
        .task(id: ipaPath) {
            isLoading = true
            icon = nil
            if let ipaPath {
                let found = await AppIconStore.shared.icon(ofIPA: ipaPath)
                guard !Task.isCancelled else { return }
                icon = found
            }
            isLoading = false
        }
    }
}
