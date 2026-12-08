import LibreTVCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var showAccount = false
    @State private var pendingClear: ClearAction?

    var body: some View {
        #if os(tvOS)
        // Like the Apple TV Settings app: who's signed in on the left, settings on the right.
        HStack(alignment: .top, spacing: 70) {
            AccountHero()
                .frame(width: 520)
                .padding(.top, 60)
            settingsList
        }
        .padding(.horizontal, 80)
        #else
        settingsList
        #endif
    }

    private var settingsList: some View {
        @Bindable var app = app
        return List {
            AccountSection { showAccount = true }

            Section("播放") {
                Toggle("过滤视频中插广告", isOn: $app.settings.filterAds)
                Toggle("自动播放下一集", isOn: $app.settings.autoplayNext)
                Toggle("过滤成人内容", isOn: $app.settings.filterAdult)
            }

            Section {
                NavigationLink {
                    SourcesSettingsView()
                } label: {
                    LabeledContent {
                        Text("已启用 \(app.enabledSources.count) / \(app.sources.count)")
                    } label: {
                        Label("点播源", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                if !app.pausedSources.isEmpty {
                    NavigationLink {
                        SourcesSettingsView()
                    } label: {
                        LabeledContent {
                            Text("\(app.pausedSources.count) 个")
                        } label: {
                            Label("已暂停的点播源", systemImage: "pause.circle")
                        }
                    }
                }
            } header: {
                Text("点播源")
            } footer: {
                Text("搜索会同时查询所有启用的点播源。连续失败的源会暂停一段时间，到时自动恢复。")
            }

            Section("数据") {
                Button("清空观看历史", role: .destructive) { pendingClear = .history }
                Button("清空搜索历史", role: .destructive) { pendingClear = .searches }
                Button("恢复为内置点播源", role: .destructive) { pendingClear = .sources }
            }

            Section {
                Text("LibreTV · 基于 LibreSpark/LibreTV 的原生客户端 · 版本 \(Self.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showAccount) {
            AccountSheet().environment(app)
        }
        .confirmationDialog(pendingClear?.question ?? "", isPresented: Binding(get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } }), titleVisibility: .visible) {
            if let action = pendingClear {
                Button(action.confirm, role: .destructive) { perform(action) }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private func perform(_ action: ClearAction) {
        switch action {
        case .history: app.clearHistory()
        case .searches: app.clearSearchHistory()
        case .sources: app.resetToBundledSources()
        }
    }
}

private enum ClearAction {
    case history, searches, sources

    var question: String {
        switch self {
        case .history: "清空当前账号的全部观看历史？登录了账号的话，其他设备上也会一起清空。"
        case .searches: "清空搜索历史？"
        case .sources: "恢复为内置点播源？你自己添加的点播源会被移除。"
        }
    }

    var confirm: String {
        switch self {
        case .history: "清空观看历史"
        case .searches: "清空搜索历史"
        case .sources: "恢复"
        }
    }
}

/// Every source with an on/off switch, ways to add more, and the ones paused after repeated failures.
struct SourcesSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var sheet: SettingsSheet?
    @State private var message: String?

    var body: some View {
        List {
            if !app.pausedSources.isEmpty {
                Section {
                    Button {
                        app.resumeAllSources()
                    } label: {
                        Label("恢复全部已暂停的点播源（\(app.pausedSources.count)）", systemImage: "play.circle")
                    }
                } footer: {
                    Text("连续搜索失败的来源会暂时不参与搜索，到时间自动恢复；搜索成功一次就会立即恢复。")
                }
            }

            Section {
                ForEach(app.sources) { source in
                    let pausedUntil = app.health[source.url].flatMap { $0.isPaused() ? $0.pausedUntil : nil }
                    Button {
                        app.toggleSource(source)
                    } label: {
                        HStack(spacing: 20) {
                            Image(systemName: source.isEnabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(source.isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            Text(source.name)
                            if source.isAdult {
                                Text("18+").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if source.isEnabled, let pausedUntil {
                                Text("已暂停 · \(pausedUntil.formatted(.relative(presentation: .named)))恢复")
                                    .font(.caption).foregroundStyle(.orange)
                            } else {
                                Text(SourceURL.hostname(of: source.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .contextMenu {
                        if pausedUntil != nil {
                            Button("立即恢复") { app.resume(source) }
                        }
                        Button("删除", role: .destructive) { app.removeSource(source) }
                    }
                }
            } header: {
                Text("点播源（已启用 \(app.enabledSources.count) / \(app.sources.count)）")
            } footer: {
                Text(Self.sourcesHint)
            }

            Section {
                Button { sheet = .server } label: { Label("连接我的 LibreTV 服务器", systemImage: "server.rack") }
                Button { sheet = .subscription } label: { Label("导入订阅链接（LibreTV / TVBox）", systemImage: "link") }
                Button { sheet = .manual } label: { Label("手动添加采集站 API", systemImage: "plus") }
            } header: {
                Text("添加点播源")
            } footer: {
                #if os(tvOS)
                Text("用 iPhone 输入更方便：Apple TV 弹出键盘时，iPhone 会收到输入通知。")
                #endif
            }
        }
        .navigationTitle("点播源")
        .sheet(item: $sheet) { kind in
            AddSourcesSheet(kind: kind) { message = $0 }
                .environment(app)
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") {}
        }
    }

    #if os(tvOS)
    private static let sourcesHint = "点一下开关。长按遥控器触控板可以立即恢复或删除。"
    #else
    private static let sourcesHint = "点一下开关，长按可以立即恢复或删除。"
    #endif
}

enum SettingsSheet: String, Identifiable {
    case server, subscription, manual
    var id: String { rawValue }
}

private struct AddSourcesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let kind: SettingsSheet
    let onDone: (String) -> Void

    @State private var url = ""
    @State private var name = ""
    @State private var detail = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(urlPrompt, text: $url)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if kind == .manual {
                        TextField("名称（可选）", text: $name)
                        TextField("详情页地址（可选，少数源需要）", text: $detail)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                } footer: {
                    Text(footer)
                }
                if let error {
                    Text(error).foregroundStyle(.orange)
                }
                Button {
                    Task { await submit() }
                } label: {
                    if isWorking { ProgressView() } else { Text(kind == .manual ? "添加" : "导入") }
                }
                .disabled(isWorking || url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .navigationTitle(navigationTitle)
        }
        .onAppear {
            if kind == .server { url = app.settings.serverURL }
        }
    }

    private var navigationTitle: String {
        switch kind {
        case .server: "连接 LibreTV 服务器"
        case .subscription: "导入订阅"
        case .manual: "添加采集站"
        }
    }

    private var urlPrompt: String {
        switch kind {
        case .server: "https://tv.example.com"
        case .subscription: "https://example.com/sources.json"
        case .manual: "https://example.com/api.php/provide/vod"
        }
    }

    private var footer: String {
        switch kind {
        case .server: "读取服务器 /api/status 中部署者预置的 DEFAULT_SOURCES 与 DEFAULT_SUBSCRIPTIONS。在浏览器里自己添加的源保存在浏览器本地，不会同步过来，请用订阅或手动添加。"
        case .subscription: "支持 LibreTV-SourceList JSON 与 TVBOX 配置（仅导入其中 type=1 的 CMS 接口）。"
        case .manual: "苹果CMS V10 接口地址，通常以 /api.php/provide/vod 结尾。"
        }
    }

    private func submit() async {
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            switch kind {
            case .server:
                let result = try await app.importer.importSources(from: url)
                app.settings.serverURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                let added = app.addSources(result.sources)
                var text = "从服务器导入了 \(added) 个新点播源（共 \(result.sources.count) 个）"
                if !result.failedSubscriptions.isEmpty { text += "，\(result.failedSubscriptions.count) 个订阅拉取失败" }
                finish(text)
            case .subscription:
                let payload = try await app.importer.subscription(url)
                let added = app.addSources(payload.sources)
                finish("导入了 \(added) 个新点播源" + (payload.name.map { "（\($0)）" } ?? ""))
            case .manual:
                guard let normalized = SourceURL.normalize(url) else { throw LibreTVError.invalidURL(url) }
                let trimmedName = name.trimmingCharacters(in: .whitespaces)
                let source = VodSource(
                    name: trimmedName.isEmpty ? SourceURL.hostname(of: normalized) : trimmedName,
                    url: normalized,
                    detail: SourceURL.normalize(detail)
                )
                _ = try await app.cms.search("test", in: source)
                finish(app.addSources([source]) > 0 ? "已添加并测试通过：\(source.name)" : "这个源已经存在")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func finish(_ text: String) {
        dismiss()
        onDone(text)
    }
}

/// Sign-in state for syncing history and favorites across devices.
private struct AccountSection: View {
    @Environment(AppModel.self) private var app
    let showLogin: () -> Void

    var body: some View {
        let sync = app.sync
        Section {
            if !sync.isConfigured {
                Text("这个版本没有配置同步服务器").foregroundStyle(.secondary)
            } else if let session = sync.session {
                #if os(iOS)
                LabeledContent("已登录", value: session.username)
                #endif
                Button {
                    Task { await sync.syncNow() }
                } label: {
                    LabeledContent {
                        if sync.isSyncing {
                            ProgressView()
                        } else if let lastSynced = sync.lastSynced {
                            Text("上次 \(lastSynced.formatted(date: .omitted, time: .shortened))")
                        }
                    } label: {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(sync.isSyncing)
                switchAccountButton(current: session.username)
                Button(role: .destructive) {
                    Task { await sync.logout() }
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } else {
                Button(action: showLogin) { Label("登录或注册账号", systemImage: "person.crop.circle.badge.plus") }
                switchAccountButton(current: "访客")
            }
            if let error = sync.lastError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: {
            Text("账号同步")
        } footer: {
            #if os(iOS)
            Text("在 iPhone、Apple TV 和电脑上登录同一个账号，观看进度和收藏会自动同步。")
            #endif
        }
    }

    /// The Apple TV is shared, so it offers the "who's watching" screen instead of a single sign-in.
    @ViewBuilder
    private func switchAccountButton(current: String) -> some View {
        #if os(tvOS)
        Button {
            app.sync.isPickingAccount = true
        } label: {
            LabeledContent {
                Text(current)
            } label: {
                Label("切换账号", systemImage: "person.2")
            }
        }
        #endif
    }
}

#if os(tvOS)
/// Left side of the Apple TV settings screen: who is signed in and whether sync is working.
private struct AccountHero: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let sync = app.sync
        let name = sync.session?.username
        VStack(spacing: 30) {
            ProfileAvatar(name: name, size: 300)
            Text(name ?? "访客").font(.title2.bold()).lineLimit(1)
            Group {
                if !sync.isConfigured {
                    Text("观看记录只保存在这台 Apple TV 上。")
                } else if name == nil {
                    Text("未登录：观看记录只保存在这台 Apple TV 上。登录账号后，会和 iPhone、电脑同步。")
                } else if sync.isSyncing {
                    Label("正在同步…", systemImage: "arrow.triangle.2.circlepath")
                } else if let lastSynced = sync.lastSynced {
                    Label("已同步 · \(lastSynced.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.icloud")
                } else {
                    Text("观看进度和收藏会和登录同一账号的设备同步。")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
#endif

struct AccountSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("用户名", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("密码（至少 6 位）", text: $password)
                        .textContentType(.password)
                } footer: {
                    Text("第一次用就点「注册」，其他设备上用同一个用户名和密码「登录」。")
                }
                Section {
                    Button { submit(register: false) } label: { centered("登录") }
                    Button { submit(register: true) } label: { centered("注册新账号") }
                }
                .disabled(isWorking || username.trimmingCharacters(in: .whitespaces).isEmpty || password.count < 6)
                if isWorking {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .navigationTitle("账号同步")
            #if os(iOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            #endif
        }
    }

    private func centered(_ text: String) -> some View {
        Text(text).frame(maxWidth: .infinity)
    }

    private func submit(register: Bool) {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.sync.login(username: username.trimmingCharacters(in: .whitespaces), password: password, register: register)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
