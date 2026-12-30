import UIKit

/// Conexión aparte para servidores de otros autores: sin cookies y con su propia caché.
enum LibraryNetwork {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 60 << 20, directory: FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Bibliotecas", isDirectory: true))
        return URLSession(configuration: config)
    }()

    private static let icons = NSCache<NSURL, UIImage>()
    private static let maxIconBytes = 5 << 20

    static func icon(_ url: URL) async -> UIImage? {
        if let hit = icons.object(forKey: url as NSURL) { return hit }
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maxIconBytes,
              let image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 180, height: 180)) else { return nil }
        icons.setObject(image, forKey: url as NSURL)
        return image
    }
}
