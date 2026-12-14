import SwiftUI
import Photos
import UIKit

struct BatchView: View {
    @AppStorage("defaultCountry") private var country = "CN"
    @AppStorage("defaultPlatform") private var platformRaw = Platform.iphone.rawValue
    @AppStorage("defaultIconSize") private var iconSize = 1024

    @State private var input = ""
    @State private var results: [AppResult] = []
    @State private var selected: Set<Int> = []
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var statusText: String?
    @State private var errorText: String?

    private let api = APIClient()
    private var platform: Platform { Platform(rawValue: platformRaw) ?? .iphone }
    private var selectedApps: [AppResult] { results.filter { selected.contains($0.trackId) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    inputCard

                    if let errorText {
                        Text(errorText)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .glassCard(cornerRadius: 16)
                    }

                    if let statusText {
                        Text(statusText)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .glassCard(cornerRadius: 16)
                    }

                    if !results.isEmpty {
                        resultsSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .navigationTitle("批量获取")
            .navigationDestination(for: AppResult.self) { app in
                AppDetailView(app: app)
            }
        }
    }

    private var inputCard: some View {
        VStack(spacing: 12) {
            Text("每行一个：App Store 链接、App ID、Bundle ID 或 App 名称")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            TextEditor(text: $input)
                .frame(minHeight: 120)
                .padding(8)
                .glassCard(cornerRadius: 14)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            Picker("平台", selection: $platformRaw) {
                ForEach(Platform.allCases) { p in
                    Text(p.title).tag(p.rawValue)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                Button {
                    if let text = UIPasteboard.general.string {
                        input = text
                    }
                } label: {
                    Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)

                Button {
                    Task { await resolve() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("解析", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(isLoading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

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
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
    }

    private var resultsSection: some View {
        VStack(spacing: 12) {
            HStack {
                Text("已选 \(selected.count) / \(results.count)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("全选") { selected = Set(results.map(\.trackId)) }
                    .buttonStyle(.glass)
                Button("清空选择") { selected = [] }
                    .buttonStyle(.glass)
            }

            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    ForEach(results) { app in
                        HStack(spacing: 10) {
                            Button {
                                toggle(app)
                            } label: {
                                Image(systemName: selected.contains(app.trackId) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selected.contains(app.trackId) ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)

                            NavigationLink(value: app) {
                                AppCard(app: app)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button {
                        Task { await saveSelected() }
                    } label: {
                        if isSaving {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                        } else {
                            Label("批量保存图标到相册（\(iconSize)×\(iconSize)）", systemImage: "photo.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isSaving || selected.isEmpty)

                    Button {
                        UIPasteboard.general.string = AppResult.catalogText(for: selectedApps)
                        statusText = "已复制 \(selectedApps.count) 个 App 的收录信息"
                    } label: {
                        Label("复制全部收录信息", systemImage: "list.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .disabled(selected.isEmpty)
                }
            }
        }
    }

    private func toggle(_ app: AppResult) {
        if selected.contains(app.trackId) {
            selected.remove(app.trackId)
        } else {
            selected.insert(app.trackId)
        }
    }

    @MainActor
    private func resolve() async {
        isLoading = true
        errorText = nil
        statusText = nil
        do {
            results = try await api.resolveBatch(input: input, country: country, platform: platform)
            selected = Set(results.map(\.trackId))
            statusText = "解析到 \(results.count) 个 App"
        } catch {
            results = []
            selected = []
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isLoading = false
    }

    @MainActor
    private func saveSelected() async {
        isSaving = true
        defer { isSaving = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            errorText = "没给相册权限，去设置里打开"
            return
        }
        var images: [UIImage] = []
        var failed = 0
        for app in selectedApps {
            do {
                let data = try await api.downloadIcon(app, size: iconSize)
                if let image = UIImage(data: data) {
                    images.append(image)
                } else {
                    failed += 1
                }
            } catch {
                failed += 1
            }
        }
        guard !images.isEmpty else {
            errorText = "图标下载失败，稍后再试"
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for image in images {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
            }
            statusText = failed == 0
                ? "已保存 \(images.count) 张图标到相册"
                : "已保存 \(images.count) 张，\(failed) 张下载失败"
        } catch {
            errorText = "保存失败，稍后再试"
        }
    }
}
