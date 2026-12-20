import SwiftUI
import UIKit

/// Wie `AsyncImage`, lädt aber über `AppNetwork.shared`, damit Bilder vom Server
/// (App-Icons, Poster von Jellyfin/Emby) auch über NetBird kommen.
struct NetImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let image, loadedURL == url {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; loadedURL = nil; return }
        if let cached = NetImageCache.shared.object(forKey: url as NSURL) {
            image = cached
            loadedURL = url
            return
        }
        do {
            let (data, response) = try await AppNetwork.shared.data(from: url)
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let img = UIImage(data: data) else { return }
            NetImageCache.shared.setObject(img, forKey: url as NSURL)
            image = img
            loadedURL = url
        } catch {
            // Platzhalter bleibt stehen
        }
    }
}

private enum NetImageCache {
    static let shared: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 200
        return c
    }()
}
