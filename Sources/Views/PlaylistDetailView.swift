import SwiftUI

/// 仿 Apple Music 标志性歌单详情页
/// - 顶部居中大圆角封面 + 歌单名 + 平台/创建者/播放量 + 红色「播放 / 随机播放」双按钮
/// - 下方完整曲目列表（点播自动把整张歌单设为播放队列）
struct PlaylistDetailView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    let playlist: RecommendedPlaylist

    @State private var tracks: [SongItem] = []
    @State private var isLoading = true
    @State private var qualitySheetSong: SongItem?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // 1. Apple Music 居中大封面头部（日推歌单自动渲染高颜值苹果红日历封面）
                VStack(spacing: 12) {
                    if playlist.playlistId == PlaylistService.dailyRecommendPlaylistId {
                        DailyCalendarArtwork(size: 224, cornerRadius: 14)
                            .shadow(color: MolanPalette.accent.opacity(0.32), radius: 18, y: 8)
                    } else {
                        CachedArtworkView(urlString: playlist.coverURL, size: 224, cornerRadius: 12)
                            .shadow(color: .black.opacity(0.20), radius: 18, y: 8)
                    }

                    VStack(spacing: 5) {
                        Text(playlist.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(MolanPalette.ink)
                            .multilineTextAlignment(.center)

                        HStack(spacing: 6) {
                            PlatformBadge(platform: playlist.platform)
                            Text(playlist.creator)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(MolanPalette.accent)
                            if !playlist.formattedPlayCount.isEmpty {
                                Text("· \(playlist.formattedPlayCount)次播放")
                                    .font(.caption)
                                    .foregroundStyle(MolanPalette.muted)
                            }
                        }

                        if !playlist.summary.isEmpty {
                            Text(playlist.summary)
                                .font(.caption)
                                .foregroundStyle(MolanPalette.muted)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .padding(.top, 8)

                // 2. Apple Music 经典「播放 / 随机播放」双按钮
                HStack(spacing: 12) {
                    Button {
                        MolanPalette.hapticLight()
                        if let first = tracks.first {
                            player.repeatMode = .listLoop
                            player.play(song: first, inList: tracks)
                        }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MolanPalette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(tracks.isEmpty)

                    Button {
                        MolanPalette.hapticLight()
                        let shuffled = tracks.shuffled()
                        if let first = shuffled.first {
                            player.repeatMode = .shuffle
                            player.play(song: first, inList: shuffled)
                        }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MolanPalette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(tracks.isEmpty)
                }
                .padding(.horizontal, 20)

                // 3. 歌单曲目列表
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView().tint(MolanPalette.accent)
                        Text("正在加载歌单曲目…")
                            .font(.caption)
                            .foregroundStyle(MolanPalette.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                } else if tracks.isEmpty {
                    Text("暂时无法获取该歌单曲目，请下拉重试或换一张歌单。")
                        .font(.subheadline)
                        .foregroundStyle(MolanPalette.muted)
                        .padding(.vertical, 44)
                        .padding(.horizontal, 24)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(tracks) { song in
                            AppleMusicSongRow(
                                song: song,
                                isCurrent: player.currentSong?.id == song.id,
                                isDownloaded: downloads.isDownloaded(song),
                                isDownloading: downloads.isDownloading(song),
                                onPlay: {
                                    MolanPalette.hapticLight()
                                    player.play(song: song, inList: tracks)
                                },
                                onQuickDownload: {
                                    MolanPalette.hapticLight()
                                    downloads.download(song: song)
                                },
                                onChooseQuality: {
                                    qualitySheetSong = song
                                }
                            )
                            Divider().padding(.leading, 80)
                        }
                    }
                }
            }
            .padding(.bottom, player.currentSong == nil ? 28 : 96)
        }
        .background(MolanPalette.cream.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadTracks(force: true)
        }
        .task {
            await loadTracks(force: false)
        }
        .confirmationDialog(
            qualitySheetSong.map { "下载「\($0.title)」" } ?? "选择下载音质",
            isPresented: Binding(
                get: { qualitySheetSong != nil },
                set: { if !$0 { qualitySheetSong = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let song = qualitySheetSong {
                ForEach(AudioQuality.pickerChoices) { q in
                    Button(q.displayName) {
                        downloads.download(song: song, quality: q)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func loadTracks(force: Bool) async {
        isLoading = true
        let fetched = await PlaylistService.shared.fetchTracks(for: playlist, forceRefresh: force)
        await MainActor.run {
            self.tracks = fetched
            self.isLoading = false
        }
    }
}

/// 仿 Apple Music 风格苹果红动态日历封面（用于「每日推荐」卡片与详情页）
struct DailyCalendarArtwork: View {
    var size: CGFloat = 176
    var cornerRadius: CGFloat = 12

    private var monthText: String {
        "\(Calendar.current.component(.month, from: Date()))月"
    }

    private var dayText: String {
        "\(Calendar.current.component(.day, from: Date()))"
    }

    var body: some View {
        ZStack {
            MolanPalette.appleRedGradient
            VStack(spacing: size * 0.02) {
                Text(monthText)
                    .font(.system(size: size * 0.12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.88))
                    .tracking(1)
                Text(dayText)
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("每日推荐")
                    .font(.system(size: size * 0.10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// 仿 Apple Music 大封面歌单卡片（用于搜索页双列网格 & 主页横向流）
struct PlaylistGridCard: View {
    let playlist: RecommendedPlaylist

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .bottomLeading) {
                    if playlist.playlistId == PlaylistService.dailyRecommendPlaylistId {
                        DailyCalendarArtwork(size: geo.size.width, cornerRadius: 12)
                            .shadow(color: MolanPalette.accent.opacity(0.24), radius: 8, y: 4)
                    } else {
                        CachedArtworkView(urlString: playlist.coverURL, size: geo.size.width, cornerRadius: 12)
                            .shadow(color: .black.opacity(0.10), radius: 6, y: 3)

                        // 左下角极简透明平台+播放量微标
                        HStack(spacing: 4) {
                            Text(playlist.platform.shortLabel)
                                .font(.system(size: 10, weight: .bold))
                            if !playlist.formattedPlayCount.isEmpty {
                                Text(playlist.formattedPlayCount)
                                    .font(.system(size: 10, weight: .medium))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                        .padding(8)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)

            Text(playlist.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MolanPalette.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(playlist.creator)
                .font(.caption2)
                .foregroundStyle(MolanPalette.muted)
                .lineLimit(1)
        }
    }
}
