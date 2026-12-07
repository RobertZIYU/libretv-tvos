import LibreTVCore
import SwiftUI
import UIKit

/// Loads cover art with a browser UA, plus the Douban Referer that doubanio.com requires (AsyncImage cannot set headers).
@MainActor
final class PosterCache {
    static let shared = PosterCache()
    private let cache = NSCache<NSString, UIImage>()
    private let http = HTTPClient()

    init() {
        cache.countLimit = 300
    }

    func image(for urlString: String) async -> UIImage? {
        if let cached = cache.object(forKey: urlString as NSString) { return cached }
        let normalized = urlString.hasPrefix("//") ? "https:" + urlString : urlString
        guard let url = URL(string: normalized) else { return nil }
        let headers = url.host?.contains("doubanio.com") == true ? ["Referer": DoubanClient.referer] : [:]
        guard let data = try? await http.data(from: url, headers: headers, timeout: 15),
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: urlString as NSString)
        return image
    }
}

struct PosterImage: View {
    let url: String?
    var title: String = ""
    @State private var image: UIImage?

    var body: some View {
        // The 2:3 base sets the size; the image is an overlay so a landscape cover is cropped, not widened.
        LinearGradient(colors: [Color(white: 0.22), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Text(title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .clipped()
        .task(id: url) {
            image = nil
            guard let url, !url.isEmpty else { return }
            image = await PosterCache.shared.image(for: url)
        }
    }
}

/// Poster with caption. The poster lifts and glows when focused; the caption stays put.
struct PosterTile: View {
    let title: String
    let pic: String?
    var subtitle: String?
    var badge: String?
    var progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.shelfSpacing / 3) {
            PosterImage(url: pic, title: title)
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Text(badge)
                            .font(.caption2.bold())
                            .padding(.horizontal, Layout.posterCorner * 0.8)
                            .padding(.vertical, Layout.posterCorner / 3)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(Layout.posterCorner * 0.8)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.black.opacity(0.5))
                                Rectangle().fill(Color.accentColor).frame(width: geo.size.width * progress)
                            }
                        }
                        .frame(height: Layout.posterCorner * 2 / 3)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Layout.posterCorner))
                .modifier(PosterFocusEffect())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout).lineLimit(1)
                Text(subtitle ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// Reads focus from the enclosing button (via PosterButtonStyle) and scales the poster.
private struct PosterFocusEffect: ViewModifier {
    @Environment(\.posterFocused) private var focused

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(focused ? 0.9 : 0), lineWidth: 4))
            .scaleEffect(focused ? 1.08 : 1)
            .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: 24, y: 16)
            .animation(.easeOut(duration: 0.18), value: focused)
    }
}

private struct PosterFocusedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var posterFocused: Bool {
        get { self[PosterFocusedKey.self] }
        set { self[PosterFocusedKey.self] = newValue }
    }
}

struct PosterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FocusReader(configuration: configuration)
    }

    private struct FocusReader: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .environment(\.posterFocused, isFocused)
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// A poster that pushes a route when selected.
struct PosterLink: View {
    let route: Route
    let title: String
    let pic: String?
    var subtitle: String?
    var badge: String?
    var progress: Double?

    var body: some View {
        NavigationLink(value: route) {
            PosterTile(title: title, pic: pic, subtitle: subtitle, badge: badge, progress: progress)
        }
        .buttonStyle(PosterButtonStyle())
    }
}

/// Standard grid of posters used by search results, history and favorites.
struct PosterGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        LazyVGrid(columns: [Layout.gridColumn], alignment: .leading, spacing: Layout.gridRowSpacing) {
            ForEach(items) { cell($0) }
        }
        .padding(.horizontal, Layout.margin)
        .padding(.vertical, Layout.gridRowSpacing / 2)
    }
}
