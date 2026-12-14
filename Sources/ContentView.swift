import SwiftUI

struct ContentView: View {
    @AppStorage("themeColor") private var themeRaw = ThemeColor.blue.rawValue

    var body: some View {
        TabView {
            Tab("搜索", systemImage: "magnifyingglass") {
                SearchView()
            }
            Tab("批量", systemImage: "square.stack.3d.up") {
                BatchView()
            }
            Tab("收藏", systemImage: "star") {
                FavoritesView()
            }
            Tab("历史", systemImage: "clock.arrow.circlepath") {
                HistoryView()
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(ThemeColor(rawValue: themeRaw)?.color ?? .blue)
    }
}

struct AppCard: View {
    var app: AppResult

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: app.iconURL(size: 100)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.15)
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(app.trackName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(app.developerName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let genre = app.primaryGenreName {
                        Text(genre)
                    }
                    if let rating = app.averageUserRating {
                        Text("★ \(rating, specifier: "%.1f")")
                    }
                    if let price = app.formattedPrice {
                        Text(price)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .glassCard(cornerRadius: 18, interactive: true)
    }
}

struct SearchView: View {
    @AppStorage("defaultCountry") private var country = "CN"
    @AppStorage("defaultPlatform") private var platformRaw = Platform.iphone.rawValue

    @State private var query = ""
    @State private var results: [AppResult] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var hasSearched = false
    @State private var lastQuery = ""
    @FocusState private var searchFocused: Bool

    private let api = APIClient()
    private var platform: Platform { Platform(rawValue: platformRaw) ?? .iphone }
    private let suggestions = ["淘宝", "微信", "支付宝", "抖音", "小红书", "哔哩哔哩", "网易云音乐", "高德地图"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    searchCard
                    controlCard

                    if query.isEmpty && results.isEmpty && !isLoading {
                        suggestionCard
                    }

                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在搜索…")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else if let errorText {
                        Text(errorText)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .glassCard(cornerRadius: 16)
                    } else if hasSearched && results.isEmpty {
                        Text("没有结果，换个关键词或地区试试")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .glassCard(cornerRadius: 16)
                    }

                    if !results.isEmpty {
                        GlassEffectContainer(spacing: 10) {
                            VStack(spacing: 10) {
                                ForEach(results) { app in
                                    NavigationLink(value: app) {
                                        AppCard(app: app)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .navigationTitle("图标猎手")
            .navigationDestination(for: AppResult.self) { app in
                AppDetailView(app: app)
            }
            .task(id: query) { await debouncedSearch() }
            .onChange(of: country) { rerunIfNeeded() }
            .onChange(of: platformRaw) { rerunIfNeeded() }
        }
    }

    private var searchCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索 App 名称，如：淘宝", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { runSearch() }
                if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                        hasSearched = false
                        errorText = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))

            Button {
                runSearch()
            } label: {
                Label("搜索", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)

            Text("直接输入 App 名称就能搜；粘贴 App Store 链接、数字 ID 或 Bundle ID 也能解析。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
    }

    private var suggestionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("热门搜索")
                .font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(suggestions, id: \.self) { name in
                    Button {
                        query = name
                        runSearch()
                    } label: {
                        Text(name)
                            .font(.subheadline)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .glassEffect(.regular.interactive(), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 20)
    }

    private var controlCard: some View {
        VStack(spacing: 12) {
            Picker("平台", selection: $platformRaw) {
                ForEach(Platform.allCases) { p in
                    Text(p.title).tag(p.rawValue)
                }
            }
            .pickerStyle(.segmented)

            NavigationLink {
                CountryPickerView(selection: $country)
            } label: {
                HStack {
                    Text("商店地区")
                    Spacer()
                    Text("\(Countries.name(for: country))（\(country)）")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            Button {
                pasteAndResolve()
            } label: {
                Label("粘贴剪贴板链接解析", systemImage: "link")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
    }

    private func debouncedSearch() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled else { return }
        await perform(text)
    }

    private func rerunIfNeeded() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lastQuery = ""
        Task { await perform(text) }
    }

    private func runSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchFocused = false
        Task { await perform(text) }
    }

    private func pasteAndResolve() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            errorText = "剪贴板是空的，先复制一个 App Store 链接"
            return
        }
        query = text
        Task { await perform(text) }
    }

    @MainActor
    private func perform(_ text: String) async {
        let key = "\(text)|\(country)|\(platformRaw)"
        guard key != lastQuery else { return }
        lastQuery = key
        isLoading = true
        errorText = nil
        hasSearched = true
        do {
            results = try await api.resolve(input: text, country: country, platform: platform)
        } catch {
            results = []
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastQuery = ""
        }
        isLoading = false
    }
}


struct CountryPickerView: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(Countries.all) { country in
                Button {
                    selection = country.code
                    dismiss()
                } label: {
                    HStack {
                        Text(country.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(country.code)
                            .foregroundStyle(.secondary)
                        if selection == country.code {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        .navigationTitle("商店地区")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct FavoritesView: View {
    @Environment(IconStore.self) private var store

    var body: some View {
        NavigationStack {
            Group {
                if store.favorites.isEmpty {
                    ContentUnavailableView("还没有收藏", systemImage: "star",
                                           description: Text("在 App 详情页点星标收藏，方便下次直接拿图标"))
                } else {
                    ScrollView {
                        GlassEffectContainer(spacing: 10) {
                            VStack(spacing: 10) {
                                ForEach(store.favorites) { app in
                                    NavigationLink(value: app) {
                                        AppCard(app: app)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                    }
                }
            }
            .navigationTitle("收藏")
            .navigationDestination(for: AppResult.self) { app in
                AppDetailView(app: app)
            }
        }
    }
}

struct HistoryView: View {
    @Environment(IconStore.self) private var store

    var body: some View {
        NavigationStack {
            Group {
                if store.history.isEmpty {
                    ContentUnavailableView("还没有记录", systemImage: "clock",
                                           description: Text("打开过的 App 会记在这里"))
                } else {
                    ScrollView {
                        GlassEffectContainer(spacing: 10) {
                            VStack(spacing: 10) {
                                ForEach(store.history) { app in
                                    NavigationLink(value: app) {
                                        AppCard(app: app)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                    }
                }
            }
            .navigationTitle("历史")
            .toolbar {
                if !store.history.isEmpty {
                    Button("清空") { store.clearHistory() }
                }
            }
            .navigationDestination(for: AppResult.self) { app in
                AppDetailView(app: app)
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("themeColor") private var themeRaw = ThemeColor.blue.rawValue
    @AppStorage("defaultCountry") private var country = "CN"
    @AppStorage("defaultPlatform") private var platformRaw = Platform.iphone.rawValue
    @AppStorage("defaultIconSize") private var iconSize = 1024
    @AppStorage("roundedPreview") private var roundedPreview = false

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        return "\(version)（\(build)）"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("主题色") {
                    HStack(spacing: 14) {
                        ForEach(ThemeColor.allCases) { theme in
                            Button {
                                themeRaw = theme.rawValue
                            } label: {
                                Circle()
                                    .fill(theme.color)
                                    .frame(width: 34, height: 34)
                                    .overlay {
                                        if themeRaw == theme.rawValue {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.title)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("默认") {
                    NavigationLink {
                        CountryPickerView(selection: $country)
                    } label: {
                        HStack {
                            Text("商店地区")
                            Spacer()
                            Text("\(Countries.name(for: country))（\(country)）")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Picker("平台", selection: $platformRaw) {
                        ForEach(Platform.allCases) { p in
                            Text(p.title).tag(p.rawValue)
                        }
                    }
                    Picker("图标尺寸", selection: $iconSize) {
                        Text("512 × 512").tag(512)
                        Text("1024 × 1024").tag(1024)
                    }
                    Toggle("预览带圆角蒙版", isOn: $roundedPreview)
                }

                Section {
                    Text("图标来自 Apple iTunes Search API 的 artwork 原图，默认输出无蒙版方图（与快捷指令版一致），圆角只影响预览不影响保存的图片。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("说明")
                }

                Section {
                    LabeledContent("版本", value: appVersionText)
                } header: {
                    Text("关于")
                }
            }
            .navigationTitle("设置")
        }
    }
}
