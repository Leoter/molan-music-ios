import SwiftUI

/// 仿 Apple Music「主页（Listen Now）」
/// - 直接拉取 QQ / 网易云 / 酷我 / 酷狗真实首页推荐歌单做横向大卡片流（点进即看真实歌单曲目）
/// - 下方为最近播放横向大封面流 + 离线与秒播缓存快览
struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var cache: MediaCacheManager
    @EnvironmentObject private var settings: AppSettingsStore

    let onQuickSearch: (String) -> Void

    @State private var featuredPlaylists: [RecommendedPlaylist] = []
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    // 1. 真实各平台首页推荐歌单横向大封面轮播
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("为你精选歌单")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(MolanPalette.ink)
                            Spacer()
                            if isLoading {
                                ProgressView()
                                    .scaleEffect(0.8)
                                    .tint(MolanPalette.accent)
                            }
                        }
                        .padding(.horizontal, 20)

                        if featuredPlaylists.isEmpty && isLoading {
                            HStack(spacing: 10) {
                                ProgressView().tint(MolanPalette.accent)
                                Text("正在加载实时推荐歌单…")
                                    .font(.subheadline)
                                    .foregroundStyle(MolanPalette.muted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(featuredPlaylists.prefix(16)) { pl in
                                        NavigationLink {
                                            PlaylistDetailView(playlist: pl)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                Text(pl.platform.displayName)
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(MolanPalette.muted)

                                                ZStack(alignment: .bottomLeading) {
                                                    CachedArtworkView(urlString: pl.coverURL, size: 176, cornerRadius: 12)
                                                        .shadow(color: .black.opacity(0.14), radius: 8, y: 4)

                                                    if !pl.formattedPlayCount.isEmpty {
                                                        Text(pl.formattedPlayCount)
                                                            .font(.system(size: 10, weight: .semibold))
                                                            .foregroundStyle(.white)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 3)
                                                            .background(.ultraThinMaterial, in: Capsule())
                                                            .environment(\.colorScheme, .dark)
                                                            .padding(8)
                                                    }
                                                }
                                                .frame(width: 176, height: 176)

                                                Text(pl.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(MolanPalette.ink)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)

                                                Text(pl.creator)
                                                    .font(.caption2)
                                                    .foregroundStyle(MolanPalette.muted)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 176)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    // 2. 最近播放横向大封面栏
                    if !player.recents.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("最近播放")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(MolanPalette.ink)
                                .padding(.horizontal, 20)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(player.recents.prefix(12)) { song in
                                        Button {
                                            MolanPalette.hapticLight()
                                            player.play(song: song, inList: player.recents)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                CachedArtworkView(urlString: song.coverURL, size: 146, cornerRadius: 10)
                                                    .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
                                                Text(song.title)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(MolanPalette.ink)
                                                    .lineLimit(1)
                                                Text(song.artist)
                                                    .font(.caption)
                                                    .foregroundStyle(MolanPalette.muted)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 146)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    // 3. 离线与智能缓存快览
                    VStack(alignment: .leading, spacing: 12) {
                        Text("离线与缓存")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(MolanPalette.ink)

                        HStack(spacing: 12) {
                            quickStatBox(
                                icon: "arrow.down.circle.fill",
                                title: "已下载",
                                value: "\(downloads.tracks.count) 首",
                                caption: downloads.formattedTotalSize
                            ) {
                                if let first = downloads.tracks.first?.song {
                                    MolanPalette.hapticLight()
                                    player.play(song: first, inList: downloads.tracks.map(\.song))
                                } else {
                                    settings.showToast("去歌单或搜索页下载喜欢的歌曲吧")
                                }
                            }

                            quickStatBox(
                                icon: "bolt.circle.fill",
                                title: "秒播缓存",
                                value: "\(cache.usage.audioCount) 首",
                                caption: "\(cache.usage.formattedTotal) / \(cache.maxCacheLimit.label)"
                            ) {
                                settings.showToast("可在「设置」调整上限与一键清理缓存")
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.top, 8)
                .padding(.bottom, player.currentSong == nil ? 28 : 96)
            }
            .background(MolanPalette.cream.ignoresSafeArea())
            .navigationTitle("主页")
            .navigationBarTitleDisplayMode(.large)
            .refreshable {
                await loadPlaylists(force: true)
            }
            .task {
                if featuredPlaylists.isEmpty {
                    await loadPlaylists(force: false)
                }
            }
        }
    }

    private func loadPlaylists(force: Bool) async {
        isLoading = true
        let list = await PlaylistService.shared.fetchRecommended(platform: nil, forceRefresh: force)
        await MainActor.run {
            self.featuredPlaylists = list
            self.isLoading = false
        }
    }

    private func quickStatBox(icon: String, title: String, value: String, caption: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(MolanPalette.accent)
                    Spacer()
                    Text(value)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(MolanPalette.ink)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MolanPalette.ink)
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(MolanPalette.muted)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(MolanPalette.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}
