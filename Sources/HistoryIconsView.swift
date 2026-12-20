import SwiftUI
import Photos

struct HistoryIconsView: View {
    let app: AppResult
    let country: String

    @State private var icons: [HistoricalIcon] = []
    @State private var isLoading = false
    @State private var progressDone = 0
    @State private var progressTotal = 0
    @State private var loadedOnce = false

    private let service = HistoryIconService()
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    private var recentIcons: [HistoricalIcon] { icons.filter(\.isRecentYear) }
    private var olderIcons: [HistoricalIcon] { icons.filter { !$0.isRecentYear } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isLoading {
                    VStack(spacing: 10) {
                        if progressTotal > 0 {
                            ProgressView(value: Double(progressDone), total: Double(progressTotal))
                        } else {
                            ProgressView()
                        }
                        Text(progressTotal > 0
                             ? "正在抓取存档… \(progressDone)/\(progressTotal)"
                             : "正在查询存档…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }

                if !recentIcons.isEmpty {
                    sectionHeader("近一年版本", count: recentIcons.reduce(0) { $0 + max($1.versions.count, 1) })
                    grid(recentIcons)
                }
                if !olderIcons.isEmpty {
                    sectionHeader("更早的图标", count: nil)
                    grid(olderIcons)
                }

                if loadedOnce && icons.isEmpty && !isLoading {
                    ContentUnavailableView(
                        "没有找到历史图标",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("这个 App 在存档里没有留下可用的旧图标。")
                    )
                    .padding(.top, 40)
                }

                if !icons.isEmpty {
                    Text("近一年按每个存档到的版本取图标，连续使用同一张图标的版本会合并显示；个别版本若存档没抓到会缺失。Legacy 存档覆盖的 App 可精确到每个版本。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("历史图标")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await load(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
        .task { await load(force: false) }
    }

    private func sectionHeader(_ title: String, count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.headline)
            if let count {
                Text("\(count) 个版本")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func grid(_ items: [HistoricalIcon]) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(items) { icon in
                NavigationLink {
                    HistoricalIconDetailView(icon: icon, app: app)
                } label: {
                    VStack(spacing: 6) {
                        AsyncImage(url: icon.sizedURL(256)) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            RoundedRectangle(cornerRadius: 18)
                                .fill(.quaternary)
                                .overlay { ProgressView() }
                        }
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 18))

                        Text(icon.versionSpanText)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if icon.versions.count > 1 {
                            Text("\(icon.versions.count) 个版本共用")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let range = icon.dateRangeText {
                            Text(range)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(icon.source.title)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .glassEffect(.regular, in: Capsule())
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func load(force: Bool) async {
        // 有缓存先展示（哪怕已过期），新鲜才直接返回；
        // 过期则带着旧结果在后台刷新，不让用户对着空白等。
        if !force, let cached = service.loadCache(trackId: app.trackId) {
            icons = cached
            loadedOnce = true
            if let age = service.cacheAge(trackId: app.trackId), age < 7 * 24 * 3600 {
                return
            }
        }
        isLoading = true
        progressDone = 0
        progressTotal = 0
        let result = await service.fetch(app: app, country: country) { done, total in
            progressDone = done
            progressTotal = total
        }
        // 抓取失败返回空时不覆盖已有结果和缓存
        if !result.isEmpty {
            icons = result
            service.saveCache(trackId: app.trackId, icons: result)
        }
        isLoading = false
        loadedOnce = true
    }
}

struct HistoricalIconDetailView: View {
    let icon: HistoricalIcon
    let app: AppResult

    @State private var size = 1024
    @State private var isSaving = false
    @State private var message: String?
    @State private var shareFile: ShareFile?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                AsyncImage(url: icon.sizedURL(size)) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 32)
                        .fill(.quaternary)
                        .overlay { ProgressView() }
                }
                .frame(maxWidth: 260)
                .clipShape(RoundedRectangle(cornerRadius: 32))
                .padding(.top, 12)

                VStack(spacing: 4) {
                    Text(icon.versionSpanText)
                        .font(.headline)
                    if let range = icon.dateRangeText {
                        Text(range)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(app.trackName) · \(icon.source.title)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if icon.versions.count > 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("使用这张图标的版本")
                            .font(.subheadline.weight(.semibold))
                        FlowChips(items: icon.versions.map { "v\($0)" })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
                }

                if icon.isResizable {
                    Picker("尺寸", selection: $size) {
                        Text("512").tag(512)
                        Text("1024").tag(1024)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await save() }
                    } label: {
                        Label(isSaving ? "保存中…" : "存到相册", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isSaving)

                    Button {
                        Task { await share() }
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.glass)
                }

                Button("复制图片链接") {
                    if let url = icon.sizedURL(size) {
                        UIPasteboard.general.string = url.absoluteString
                        message = "已复制图片链接"
                    }
                }
                .buttonStyle(.glass)
            }
            .padding()
        }
        .navigationTitle("历史图标")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareFile) { file in
            ActivityView(items: [file.url])
        }
    }

    private func currentImageData() async -> Data? {
        guard let url = icon.sizedURL(size) else { return nil }
        return try? await URLSession.shared.data(from: url).0
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        guard let data = await currentImageData(), let image = UIImage(data: data) else {
            message = "图片下载失败，请重试"
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            message = "没给相册权限，去设置里打开"
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            message = "已保存到相册"
        } catch {
            message = "保存失败：\(error.localizedDescription)"
        }
    }

    private func share() async {
        guard let data = await currentImageData() else {
            message = "图片下载失败，请重试"
            return
        }
        let name = "\(app.trackName)-history-icon-\(size).png"
            .replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
            shareFile = ShareFile(url: url)
        } catch {
            message = "分享准备失败，请重试"
        }
    }
}

struct FlowChips: View {
    let items: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .glassEffect(.regular, in: Capsule())
            }
        }
    }
}
