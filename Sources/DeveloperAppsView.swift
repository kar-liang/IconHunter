import SwiftUI

struct DeveloperAppsView: View {
    var artistId: Int
    var developerName: String
    var country: String
    var platform: Platform

    @State private var apps: [AppResult] = []
    @State private var isLoading = true
    @State private var errorText: String?

    private let api = APIClient()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                } else if let errorText {
                    Text(errorText)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .glassCard(cornerRadius: 16)
                } else {
                    GlassEffectContainer(spacing: 10) {
                        VStack(spacing: 10) {
                            ForEach(apps) { app in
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
        .navigationTitle(developerName)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: AppResult.self) { app in
            AppDetailView(app: app)
        }
        .task {
            await load()
        }
    }

    @MainActor
    private func load() async {
        isLoading = true
        errorText = nil
        do {
            apps = try await api.lookupArtist(artistId: artistId, country: country, platform: platform)
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isLoading = false
    }
}
