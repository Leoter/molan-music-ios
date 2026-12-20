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
                .tint(MolanPalette.green)
                .preferredColorScheme(settings.preferredColorScheme)
        }
    }
}

struct RootContainerView: View {
    enum TabItem: Hashable {
        case discover
        case library
        case settings
    }

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var selectedTab: TabItem = .discover
    @State private var showFullPlayer = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                DiscoverView()
                    .tabItem {
                        Label("发现", systemImage: "waveform")
                    }
                    .tag(TabItem.discover)

                LibraryView()
                    .tabItem {
                        Label("曲库", systemImage: "music.note.list")
                    }
                    .tag(TabItem.library)

                SettingsView()
                    .tabItem {
                        Label("设置", systemImage: "slider.horizontal.3")
                    }
                    .tag(TabItem.settings)
            }

            // 悬浮于原生 TabBar 上方的家族式迷你播放条
            if player.currentSong != nil {
                MiniPlayerBar {
                    showFullPlayer = true
                }
                .padding(.bottom, 54)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // 全局轻量化 Toast 提示
            if let toast = settings.toastMessage {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MolanPalette.onGreen)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(MolanPalette.green, in: Capsule())
                    .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
                    .padding(.bottom, player.currentSong == nil ? 70 : 126)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: player.currentSong?.id)
        .sheet(isPresented: $showFullPlayer) {
            PlayerSheetView()
                .environmentObject(player)
                .environmentObject(DownloadStore.shared)
                .preferredColorScheme(settings.preferredColorScheme)
        }
    }
}
