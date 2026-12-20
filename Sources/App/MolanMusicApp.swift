import SwiftUI

@main
struct MolanMusicApp: App {
    @StateObject private var player = AudioPlayerManager.shared
    @StateObject private var downloads = DownloadStore.shared
    @StateObject private var settings = AppSettingsStore.shared
    @StateObject private var cache = MediaCacheManager.shared

    var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(player)
                .environmentObject(downloads)
                .environmentObject(settings)
                .environmentObject(cache)
                .tint(MolanPalette.accent)
                .preferredColorScheme(settings.preferredColorScheme)
        }
    }
}

/// 仿 Apple Music 经典 4 标签容器（主页 / 资料库 / 搜索 / 设置）+ 悬浮毛玻璃迷你条
struct RootContainerView: View {
    enum TabItem: Hashable {
        case home
        case library
        case search
        case settings
    }

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var selectedTab: TabItem = .home
    @State private var pendingSearchQuery = ""
    @State private var showFullPlayer = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                HomeView { keyword in
                    pendingSearchQuery = keyword
                    selectedTab = .search
                }
                .tabItem {
                    Label("主页", systemImage: "house.fill")
                }
                .tag(TabItem.home)

                LibraryView()
                    .tabItem {
                        Label("资料库", systemImage: "music.note.house.fill")
                    }
                    .tag(TabItem.library)

                DiscoverView(externalQuery: $pendingSearchQuery)
                    .tabItem {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                    .tag(TabItem.search)

                SettingsView()
                    .tabItem {
                        Label("设置", systemImage: "gearshape.fill")
                    }
                    .tag(TabItem.settings)
            }

            // 仿 Apple Music 悬浮毛玻璃迷你播放条
            if player.currentSong != nil {
                MiniPlayerBar {
                    showFullPlayer = true
                }
                .padding(.bottom, 52)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // 全局轻量化毛玻璃 Toast 提示
            if let toast = settings.toastMessage {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(MolanPalette.accent, in: Capsule())
                    .shadow(color: .black.opacity(0.20), radius: 10, y: 4)
                    .padding(.bottom, player.currentSong == nil ? 72 : 124)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: player.currentSong?.id)
        .sheet(isPresented: $showFullPlayer) {
            PlayerSheetView()
                .environmentObject(player)
                .environmentObject(DownloadStore.shared)
        }
    }
}
