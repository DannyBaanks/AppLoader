import SwiftUI
import UIKit

/// Icono publicado por una biblioteca activa.
struct RemoteIconView: View {
    let name: String
    let url: URL?
    var size: CGFloat = 48

    @State private var icon: UIImage?

    var body: some View {
        Group {
            if let icon {
                IconImage(image: icon, size: size)
            } else {
                ALAppInitialsIcon(name: name, size: size)
            }
        }
        .task(id: url) {
            guard let url else { return }
            let found = await LibraryNetwork.icon(url)
            if !Task.isCancelled { icon = found }
        }
    }
}
