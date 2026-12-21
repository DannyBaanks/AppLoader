import SwiftUI
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

/// Paleta de Música alineada con el resto de AppLoader (DesignTokens): fondos del sistema,
/// texto primario/secundario y un solo color de acción (el acento de la app).
/// Los nombres `neonGreen` / `electricPurple` se conservan para no tocar cada vista; ambos
/// apuntan ahora al acento.
public enum ISyTheme {
    public static let background = Color(uiColor: .systemGroupedBackground)
    public static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    public static let surfaceElevated = Color(uiColor: .tertiarySystemGroupedBackground)
    public static let neonGreen = Color.accentColor
    public static let electricPurple = Color.accentColor
    public static let textPrimary = Color.primary
    public static let textSecondary = Color.secondary
    public static let border = Color(uiColor: .separator).opacity(0.45)
    public static let danger = Color.red

    public static let accentGradient = LinearGradient(
        colors: [Color.accentColor, Color.accentColor],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

public struct MalbolgatoBadge: View {
    public var size: CGFloat = 28

    public init(size: CGFloat = 28) {
        self.size = size
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(ISyTheme.surfaceElevated)
                .overlay(
                    Circle().stroke(ISyTheme.accentGradient, lineWidth: 1.5)
                )
            VStack(spacing: 1) {
                HStack(spacing: size * 0.22) {
                    TriangleEar()
                        .fill(ISyTheme.electricPurple)
                        .frame(width: size * 0.22, height: size * 0.2)
                    TriangleEar()
                        .fill(ISyTheme.electricPurple)
                        .frame(width: size * 0.22, height: size * 0.2)
                }
                RoundedRectangle(cornerRadius: size * 0.18)
                    .fill(ISyTheme.surface)
                    .frame(width: size * 0.58, height: size * 0.42)
                    .overlay(
                        HStack(spacing: size * 0.14) {
                            Circle().fill(ISyTheme.neonGreen).frame(width: size * 0.11, height: size * 0.11)
                            Circle().fill(ISyTheme.neonGreen).frame(width: size * 0.11, height: size * 0.11)
                        }
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Malbolgato")
    }
}

private struct TriangleEar: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

public struct ArtworkImageView: View {
    public let url: URL?
    public let audioURL: URL?
    public let title: String
    public var cornerRadius: CGFloat = 12
    public var size: CGFloat? = nil

    public init(
        url: URL?,
        audioURL: URL? = nil,
        title: String,
        cornerRadius: CGFloat = 12,
        size: CGFloat? = nil
    ) {
        self.url = url
        self.audioURL = audioURL
        self.title = title
        self.cornerRadius = cornerRadius
        self.size = size
    }

    public var body: some View {
        Group {
            #if canImport(UIKit)
            if let image = ArtworkCache.shared.image(forArtworkURL: url, audioURL: audioURL) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
            #else
            placeholder
            #endif
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(ISyTheme.border, lineWidth: 1)
        )
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [
                    ISyTheme.surfaceElevated,
                    ISyTheme.surface,
                    ISyTheme.surfaceElevated
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "waveform")
                .font(.system(size: (size ?? 120) * 0.34, weight: .semibold))
                .foregroundStyle(ISyTheme.neonGreen)
        }
    }
}

#if canImport(UIKit)
public final class ArtworkCache {
    public static let shared = ArtworkCache()
    private let cache = NSCache<NSString, UIImage>()
    private var missSet = Set<String>()

    private init() {
        cache.countLimit = 200
        cache.totalCostLimit = 36 * 1024 * 1024
    }

    public func clear() {
        cache.removeAllObjects()
        missSet.removeAll()
    }

    public func image(for url: URL) -> UIImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else {
            return nil
        }
        cache.setObject(img, forKey: key, cost: data.count)
        return img
    }

    public func image(forArtworkURL url: URL?, audioURL: URL?) -> UIImage? {
        if let url, let img = image(for: url) {
            return img
        }
        guard let audioURL else { return nil }
        let keyStr = "emb::" + audioURL.path
        let key = keyStr as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        if missSet.contains(keyStr) {
            return nil
        }
        let asset = AVURLAsset(url: audioURL)
        for item in asset.commonMetadata {
            if item.commonKey == .commonKeyArtwork,
               let data = item.dataValue,
               let img = UIImage(data: data) {
                cache.setObject(img, forKey: key, cost: data.count)
                return img
            }
        }
        missSet.insert(keyStr)
        return nil
    }

    public func image(fromDataURL dataURL: String?) -> UIImage? {
        guard let dataURL, let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }
}
#endif
