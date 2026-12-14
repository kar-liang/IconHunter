import SwiftUI
import Photos
import UIKit

struct AppDetailView: View {
    var app: AppResult

    @Environment(IconStore.self) private var store
    @AppStorage("defaultCountry") private var country = "CN"
    @AppStorage("defaultPlatform") private var platformRaw = Platform.iphone.rawValue
    @AppStorage("defaultIconSize") private var iconSize = 1024
    @AppStorage("roundedPreview") private var roundedPreview = false

    @State private var toast: String?
    @State private var shareFile: ShareFile?
    @State private var isWorking = false

    private let api = APIClient()
    private var platform: Platform { Platform(rawValue: platformRaw) ?? .iphone }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                iconCard
                actionCard
                NavigationLink {
                    HistoryIconsView(app: app, country: country)
                } label: {
                    HStack {
                        Label("历史图标", systemImage: "clock.arrow.circlepath")
                        Spacer()
                        Text("历代版本图标")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .glassCard(cornerRadius: 18, interactive: true)
                }
                .buttonStyle(.plain)
                if let artistId = app.artistId {
                    NavigationLink {
                        DeveloperAppsView(artistId: artistId, developerName: app.developerName,
                                          country: country, platform: platform)
                    } label: {
                        HStack {
                            Label("该开发者的全部 App", systemImage: "person.crop.rectangle.stack")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .glassCard(cornerRadius: 18, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                infoCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .navigationTitle(app.trackName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.toggleFavorite(app)
                } label: {
                    Image(systemName: store.isFavorite(app) ? "star.fill" : "star")
                }
            }
            if isWorking {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                }
            }
        }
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
        .onAppear {
            store.record(app)
        }
    }

    private var iconCard: some View {
        VStack(spacing: 14) {
            AsyncImage(url: app.iconURL(size: iconSize)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.15)
            }
            .frame(width: 180, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: roundedPreview ? 40 : 0, style: .continuous))

            Picker("尺寸", selection: $iconSize) {
                Text("512").tag(512)
                Text("1024").tag(1024)
            }
            .pickerStyle(.segmented)

            Toggle("圆角预览", isOn: $roundedPreview)
        }
        .padding(16)
        .glassCard(cornerRadius: 24)
    }

    private var actionCard: some View {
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
                        if let url = app.iconURL(size: iconSize) {
                            UIPasteboard.general.string = url.absoluteString
                            showToast("图片链接已复制")
                        }
                    } label: {
                        Label("复制图片链接", systemImage: "link")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }

                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = app.catalogText
                        showToast("收录信息已复制")
                    } label: {
                        Label("复制收录信息", systemImage: "list.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)

                    Button {
                        UIPasteboard.general.string = app.catalogJSON
                        showToast("JSON 已复制")
                    } label: {
                        Label("复制 JSON", systemImage: "curlybraces")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }

                if let bundleId = app.bundleId {
                    Button {
                        UIPasteboard.general.string = bundleId
                        showToast("Bundle ID 已复制")
                    } label: {
                        Label("复制 Bundle ID", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }

                if let raw = app.trackViewUrl, let url = URL(string: raw) {
                    Link(destination: url) {
                        Label("在 App Store 打开", systemImage: "bag")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    private var infoCard: some View {
        VStack(spacing: 0) {
            infoRow("名称", app.trackName)
            infoRow("开发者", app.developerName)
            infoRow("类别", app.primaryGenreName)
            infoRow("版本", app.version)
            infoRow("更新日期", app.releaseDateText)
            infoRow("价格", app.formattedPrice)
            if let rating = app.averageUserRating {
                infoRow("评分", String(format: "%.1f（%d 条）", rating, app.userRatingCount ?? 0))
            }
            infoRow("最低系统", app.minimumOsVersion.map { "iOS \($0)" })
            infoRow("大小", app.fileSizeText)
            infoRow("Bundle ID", app.bundleId)
            infoRow("App ID", String(app.trackId))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .glassCard(cornerRadius: 20)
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

    @MainActor
    private func saveToPhotos() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try await api.downloadIcon(app, size: iconSize)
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
            showToast("已保存 \(iconSize)×\(iconSize) 图标到相册")
        } catch {
            showToast((error as? LocalizedError)?.errorDescription ?? "保存失败，稍后再试")
        }
    }

    @MainActor
    private func prepareShare() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try await api.downloadIcon(app, size: iconSize)
            let name = "\(app.trackName)-icon-\(iconSize).png"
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

struct ShareFile: Identifiable {
    var url: URL
    var id: String { url.path }
}

struct ActivityView: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
