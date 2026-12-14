import SwiftUI
import Photos
import UIKit

struct HistoryIconsView: View {
    var app: AppResult
    var country: String

    @State private var icons: [HistoricalIcon] = []
    @State private var isLoading = true
    @State private var hasLoaded = false

    private let service = HistoryIconService()
    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if isLoading && icons.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在查存档…\nWayback 逐年快照解析可能需要十几秒")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 32)
                } else if icons.isEmpty && hasLoaded {
                    ContentUnavailableView("没有找到历史图标", systemImage: "clock.badge.questionmark",
                                           description: Text("Legacy 与 Wayback 存档里暂时没有这个 App 的历史图标"))
                } else {
                    Text("共 \(icons.count) 张不同图标，数据源：Legacy 存档 + Wayback 存档")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(icons) { icon in
                            NavigationLink(value: icon) {
                                iconCell(icon)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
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
            if isLoading && !icons.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                }
            }
        }
        .navigationDestination(for: HistoricalIcon.self) { icon in
            HistoricalIconDetailView(icon: icon, appName: app.trackName)
        }
        .task {
            await load(force: false)
        }
    }

    private func iconCell(_ icon: HistoricalIcon) -> some View {
        VStack(spacing: 8) {
            AsyncImage(url: icon.sizedURL(256)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.15)
            }
            .frame(width: 84, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            Text(icon.label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            if let dateText = icon.dateText, icon.version != nil {
                Text(dateText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(icon.source.title)
                .font(.caption2)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .glassCard(cornerRadius: 18, interactive: true)
    }

    @MainActor
    private func load(force: Bool) async {
        if !force, let cached = service.loadCache(trackId: app.trackId) {
            icons = cached
            hasLoaded = true
            let age = service.cacheAge(trackId: app.trackId) ?? .infinity
            if age < 7 * 24 * 3600 {
                isLoading = false
                return
            }
        }
        isLoading = true
        let fetched = await service.fetch(app: app, country: country)
        if !fetched.isEmpty {
            icons = fetched
            service.saveCache(trackId: app.trackId, icons: fetched)
        }
        hasLoaded = true
        isLoading = false
    }
}

struct HistoricalIconDetailView: View {
    var icon: HistoricalIcon
    var appName: String

    @AppStorage("defaultIconSize") private var iconSize = 1024
    @State private var toast: String?
    @State private var shareFile: ShareFile?
    @State private var isWorking = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 14) {
                    AsyncImage(url: icon.sizedURL(iconSize)) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.15)
                    }
                    .frame(width: 200, height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 44, style: .continuous))

                    if icon.isResizable {
                        Picker("尺寸", selection: $iconSize) {
                            Text("512").tag(512)
                            Text("1024").tag(1024)
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Text("存档原图（尺寸以存档为准）")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .glassCard(cornerRadius: 24)

                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        Button {
                            Task { await saveToPhotos() }
                        } label: {
                            Label("保存图标到相册", systemImage: "photo.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)

                        HStack(spacing: 10) {
                            Button {
                                Task { await prepareShare() }
                            } label: {
                                Label("分享图标", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)

                            Button {
                                if let url = icon.sizedURL(iconSize) {
                                    UIPasteboard.general.string = url.absoluteString
                                    showToast("图片链接已复制")
                                }
                            } label: {
                                Label("复制图片链接", systemImage: "link")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }

                VStack(spacing: 0) {
                    infoRow("App", appName)
                    infoRow("版本", icon.version.map { "v\($0)" })
                    infoRow("日期", icon.dateText)
                    infoRow("来源", icon.source.title)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .glassCard(cornerRadius: 20)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .navigationTitle(icon.label)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareFile) { file in
            ActivityView(items: [file.url])
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toast)
    }

    @ViewBuilder
    private func infoRow(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack {
                Text(title)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .multilineTextAlignment(.trailing)
            }
            .font(.subheadline)
            .padding(.vertical, 8)
            Divider()
        }
    }

    private func download() async throws -> Data {
        guard let url = icon.sizedURL(iconSize) else { throw APIError.badURL }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw APIError.http(http.statusCode)
        }
        return data
    }

    @MainActor
    private func saveToPhotos() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try await download()
            guard let image = UIImage(data: data) else {
                showToast("图片解析失败")
                return
            }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                showToast("没给相册权限，去设置里打开")
                return
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            showToast("已保存到相册")
        } catch {
            showToast((error as? LocalizedError)?.errorDescription ?? "保存失败，稍后再试")
        }
    }

    @MainActor
    private func prepareShare() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try await download()
            let name = "\(appName)-history-icon-\(icon.label).png"
                .replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try data.write(to: url)
            shareFile = ShareFile(url: url)
        } catch {
            showToast((error as? LocalizedError)?.errorDescription ?? "下载失败，稍后再试")
        }
    }

    @MainActor
    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == text { toast = nil }
        }
    }
}
