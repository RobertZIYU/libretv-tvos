import SwiftUI

/// "Who's watching": continue as a saved account, add one, or watch as a guest. Shown at Apple TV launch.
struct AccountPickerView: View {
    @Environment(AppModel.self) private var app
    @State private var addingAccount = false

    var body: some View {
        let sync = app.sync
        VStack(spacing: 70) {
            Text("谁在看 LibreTV？").font(.system(size: 64, weight: .bold))
            GeometryReader { geo in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 56) {
                    ForEach(sync.accounts, id: \.self) { name in
                        ProfileTile(title: name, avatar: ProfileAvatar(name: name)) { sync.choose(name) }
                            .contextMenu {
                                Button("从这台设备移除", role: .destructive) { Task { await sync.remove(name) } }
                            }
                    }
                    ProfileTile(title: "添加账号", avatar: ProfileAvatar(name: nil, symbol: "plus", color: Color(white: 0.22))) { addingAccount = true }
                    ProfileTile(title: "访客", avatar: ProfileAvatar(name: nil)) { sync.choose(nil) }
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 40)
                    .frame(minWidth: geo.size.width)
                }
                .scrollClipDisabled()
            }
            .frame(height: 420)
            Text(sync.accounts.isEmpty
                 ? "登录账号后，观看进度和收藏会在 iPhone、Apple TV 和电脑间同步。访客的记录只留在这台设备上。"
                 : "每个账号有自己的观看记录和收藏。长按头像可以从这台设备移除。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1200)
            if let error = sync.lastError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Color(red: 0.08, green: 0.06, blue: 0.18), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .sheet(isPresented: $addingAccount) {
            AccountSheet().environment(app)
        }
    }

    /// A stable color per name, so each person keeps the same avatar.
    static func color(for name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.36, green: 0.17, blue: 0.79), Color(red: 0.93, green: 0.33, blue: 0.47), Color(red: 0.13, green: 0.59, blue: 0.86),
            Color(red: 0.95, green: 0.6, blue: 0.2), Color(red: 0.2, green: 0.7, blue: 0.5), Color(red: 0.55, green: 0.35, blue: 0.25),
        ]
        let hash = name.unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
        return palette[abs(hash % palette.count)]
    }
}

/// A round avatar: the name's first letter on its color, or a symbol (the guest's by default when there's no name).
struct ProfileAvatar: View {
    let name: String?
    var symbol: String?
    var color: Color?
    var size: CGFloat = 220

    var body: some View {
        Circle()
            .fill((color ?? name.map(AccountPickerView.color) ?? Color(white: 0.32)).gradient)
            .frame(width: size, height: size)
            .overlay {
                if let name, symbol == nil {
                    Text(name.prefix(1).uppercased()).font(.system(size: size * 0.45, weight: .bold))
                } else {
                    Image(systemName: symbol ?? "person.fill").font(.system(size: size * 0.36, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
    }
}

private struct ProfileTile: View {
    let title: String
    let avatar: ProfileAvatar
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 24) {
                avatar
                    .modifier(ProfileFocusEffect())
                Text(title).font(.headline).lineLimit(1).frame(maxWidth: 260)
            }
        }
        .buttonStyle(PosterButtonStyle())
    }
}

private struct ProfileFocusEffect: ViewModifier {
    @Environment(\.posterFocused) private var focused

    func body(content: Content) -> some View {
        content
            .overlay(Circle().stroke(.white, lineWidth: focused ? 8 : 0))
            .scaleEffect(focused ? 1.12 : 1)
            .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: 30, y: 18)
            .animation(.easeOut(duration: 0.18), value: focused)
    }
}
