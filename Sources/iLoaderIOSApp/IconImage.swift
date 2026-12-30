import SwiftUI
import UIKit

/// Un icono de app con la forma de los de Inicio y un borde fino para que uno blanco no se pierda en el fondo.
struct IconImage: View {
    let image: UIImage
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.strokeBorder(ALColor.separator, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
