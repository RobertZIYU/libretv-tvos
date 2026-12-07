import LibreTVCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var sheet: SettingsSheet?
    @State private var showAccount = false
    @State private var message: String?

    var body: some View {
        @Bindable var app = app
        List {
            AccountSection { showAccount = true }

            Section {
                Button { sheet = .server } label: {
                    Label("连接我的 LibreTV 服务器", systemImage: "server.rack")
                }
                Button { sheet = .subscription } label: {
                    Label("导入订阅链接（LibreTV / TVBox）", systemImage: "link")
                }
                Button { sheet = .manual } label: {
                    Label("手动添加采集站 API", systemImage: "plus")
                }
            } header: {
                Text("添加点播源")
            } footer: {
                #if os(tvOS)
                Text("用 iPhone 输入更方便：Apple TV 弹出键盘时，iPhone 会收到输入通知。")
                #endif
            }

            Section("点播源（已启用 \(app.enabledSources.count) / \(app.sources.count)）") {
                if app.sources.isEmpty {
                    Text("暂无点播源").foregroundStyle(.secondary)
                }
                ForEach(app.sources) { source in
                    Button {
                        app.toggleSource(source)
                    } label: {
                        HStack {
                            Image(systemName: source.isEnabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(source.isEnabled ? Color.accentColor : .secondary)
                            VStack(alignment: .leading) {
                                Text(source.name)
                                Text(source.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if source.isAdult {
                                Spacer()
                                Text("18+").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu {
                        Button("删除", role: .destructive) { app.removeSource(source) }
                    }
                }
            }

            if !app.pausedSources.isEmpty {
                Section {
                    ForEach(app.pausedSources) { source in
                        Button {
                            app.resume(source)
                        } label: {
                            HStack {
                                Text(source.name)
                                Spacer()
                                if let until = app.health[source.url]?.pausedUntil {
                                    Text("\(until, style: .relative)后自动恢复").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Button("全部恢复") { app.resumeAllSources() }
                } header: {
                    Text("已暂停的点播源（\(app.pausedSources.count)）")
                } footer: {
                    Text("连续搜索失败的来源会暂时不参与搜索，到时间自动恢复；搜索成功一次就会立即恢复。点一下可以马上恢复。")
                }
            }

            Section("播放") {
                Toggle("过滤视频中插广告", isOn: $app.settings.filterAds)
                Toggle("自动播放下一集", isOn: $app.settings.autoplayNext)
                Toggle("过滤成人内容", isOn: $app.settings.filterAdult)
            }

            Section("数据") {
                Button("清空观看历史", role: .destructive) { app.clearHistory() }
                Button("清空搜索历史", role: .destructive) { app.clearSearchHistory() }
                Button("恢复为内置点播源（Sources.json）", role: .destructive) { app.resetToBundledSources() }
            }

            Section {
                Text("LibreTV · 基于 LibreSpark/LibreTV 的原生客户端")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $sheet) { kind in
            AddSourcesSheet(kind: kind) { message = $0 }
                .environment(app)
        }
        .sheet(isPresented: $showAccount) {
            AccountSheet().environment(app)
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") {}
        }
    }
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

    /// The Apple TV is shared, so it offers the "who's watching" screen instead of a single sign-in.
    @ViewBuilder
    private var switchAccountButton: some View {
        #if os(tvOS)
        Button { app.sync.isPickingAccount = true } label: { Label("切换账号", systemImage: "person.2") }
        #endif
    }

    var body: some View {
        let sync = app.sync
        Section {
            if !sync.isConfigured {
                Text("这个版本没有配置同步服务器").foregroundStyle(.secondary)
            } else if let session = sync.session {
                LabeledContent("已登录", value: session.username)
                Button {
                    Task { await sync.syncNow() }
                } label: {
                    HStack {
                        Text("立即同步")
                        Spacer()
                        if sync.isSyncing {
                            ProgressView()
                        } else if let lastSynced = sync.lastSynced {
                            Text("上次同步：\(lastSynced.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(sync.isSyncing)
                switchAccountButton
                Button("退出登录", role: .destructive) { Task { await sync.logout() } }
            } else {
                Button(action: showLogin) { Label("登录或注册账号", systemImage: "person.crop.circle") }
                switchAccountButton
            }
            if let error = sync.lastError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: {
            Text("账号同步")
        } footer: {
            #if os(tvOS)
            Text("当前：\(sync.session?.username ?? "访客")。")
            #endif
            Text("在 iPhone、Apple TV 和电脑上登录同一个账号，观看进度和收藏会自动同步。")
        }
    }
}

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
