import SwiftUI

/// 仿 Apple Music「资料库」页
/// - 顶部标志性红图标分类导航（已下载 / 喜爱的歌曲 / 最近播放）
/// - 下方经典 2 列「最近添加」大封面方格墙
struct LibraryView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var settings: AppSettingsStore

    private var recentAddedSongs: [SongItem] {
        var seen = Set<String>()
        var combined: [SongItem] = []
        for s in downloads.tracks.map(\.song) + player.favorites + player.recents {
            if seen.insert(s.id).inserted {
                combined.append(s)
            }
        }
        return combined
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // 1. 经典 Apple Music 资料库分类行
                    VStack(spacing: 0) {
                        NavigationLink {
                            DownloadedTracksPage()
                        } label: {
                            libraryCategoryRow(
                                icon: "arrow.down.circle",
                                title: "已下载",
                                count: downloads.tracks.count
                            )
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 56)

                        NavigationLink {
                            SimpleSongListPage(title: "喜爱的歌曲", songs: player.favorites, emptyTip: "播放时点击红心，喜爱的歌曲会收集在这里。")
                        } label: {
                            libraryCategoryRow(
                                icon: "heart",
                                title: "喜爱的歌曲",
                                count: player.favorites.count
                            )
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 56)

                        NavigationLink {
                            SimpleSongListPage(title: "最近播放", songs: player.recents, emptyTip: "去搜索并播放一首歌，听过的会自动缓存在本地。")
                        } label: {
                            libraryCategoryRow(
                                icon: "clock",
                                title: "最近播放",
                                count: player.recents.count
                            )
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 20)
                    }

                    // 2. 正在下载任务实时卡片
                    if !downloads.activeTasks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("正在下载")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(MolanPalette.ink)
                            ForEach(downloads.activeTasks) { task in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(task.song.title)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(Int(task.progress * 100))%")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(MolanPalette.accent)
                                    }
                                    ProgressView(value: task.progress, total: 1)
                                        .tint(MolanPalette.accent)
                                    Text(task.statusText)
                                        .font(.caption2)
                                        .foregroundStyle(MolanPalette.muted)
                                }
                                .molanCard(cornerRadius: 12, padding: 12)
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    // 3. 经典 Apple Music 2 列「最近添加」封面方格墙
                    VStack(alignment: .leading, spacing: 14) {
                        Text("最近添加")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(MolanPalette.ink)
                            .padding(.horizontal, 20)

                        if recentAddedSongs.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "music.note.house")
                                    .font(.system(size: 40))
                                    .foregroundStyle(MolanPalette.accent)
                                Text("资料库还是空的")
                                    .font(.headline)
                                    .foregroundStyle(MolanPalette.ink)
                                Text("去「搜索」找喜欢的歌播放、喜爱或下载，封面会出现在这里。")
                                    .font(.subheadline)
                                    .foregroundStyle(MolanPalette.muted)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 44)
                            .padding(.horizontal, 28)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                                spacing: 18
                            ) {
                                ForEach(recentAddedSongs.prefix(24)) { song in
                                    Button {
                                        MolanPalette.hapticLight()
                                        player.play(song: song, inList: recentAddedSongs)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            GeometryReader { geo in
                                                CachedArtworkView(urlString: song.coverURL, size: geo.size.width, cornerRadius: 10)
                                                    .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
                                            }
                                            .aspectRatio(1, contentMode: .fit)

                                            Text(song.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(MolanPalette.ink)
                                                .lineLimit(1)
                                            Text(song.artist)
                                                .font(.caption)
                                                .foregroundStyle(MolanPalette.muted)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, player.currentSong == nil ? 28 : 96)
            }
            .background(MolanPalette.cream.ignoresSafeArea())
            .navigationTitle("资料库")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private func libraryCategoryRow(icon: String, title: String, count: Int) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(MolanPalette.accent)
                .frame(width: 26)
            Text(title)
                .font(.title3)
                .foregroundStyle(MolanPalette.ink)
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(MolanPalette.muted)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

// MARK: - 资料库二级页：已下载离线音乐

private struct DownloadedTracksPage: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var shareFileURL: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Apple Music 经典「播放 / 随机播放」双按钮栏
                if !downloads.tracks.isEmpty {
                    HStack(spacing: 12) {
                        actionPill(icon: "play.fill", title: "播放") {
                            let list = downloads.tracks.map(\.song)
                            if let first = list.first {
                                player.repeatMode = .listLoop
                                player.play(song: first, inList: list)
                            }
                        }
                        actionPill(icon: "shuffle", title: "随机播放") {
                            let list = downloads.tracks.map(\.song).shuffled()
                            if let first = list.first {
                                player.repeatMode = .shuffle
                                player.play(song: first, inList: list)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    Text("共 \(downloads.tracks.count) 首 · 占用 \(downloads.formattedTotalSize) · 可在系统「文件」App 直接导出")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                        .padding(.horizontal, 20)
                }

                if downloads.tracks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.largeTitle)
                            .foregroundStyle(MolanPalette.accent)
                        Text("暂无已下载歌曲")
                            .font(.headline)
                        Text("下载后的无损/MP3 文件支持完全离线播放与文件导出。")
                            .font(.subheadline)
                            .foregroundStyle(MolanPalette.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(downloads.tracks) { track in
                            HStack(spacing: 12) {
                                CachedArtworkView(urlString: track.song.coverURL, size: 48, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.song.title)
                                        .font(.body)
                                        .foregroundStyle(player.currentSong?.id == track.song.id ? MolanPalette.accent : MolanPalette.ink)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        LosslessBadgeView(label: track.quality.shortBadge)
                                        Text("\(track.song.artist) · \(track.formattedSize)")
                                            .font(.caption)
                                            .foregroundStyle(MolanPalette.muted)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Menu {
                                    Button {
                                        shareFileURL = track.localURL
                                    } label: {
                                        Label("导出 / 分享音频文件", systemImage: "square.and.arrow.up")
                                    }
                                    Button(role: .destructive) {
                                        downloads.deleteTrack(track)
                                        settings.showToast("已删除离线文件")
                                    } label: {
                                        Label("从已下载移除", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(MolanPalette.muted)
                                        .frame(width: 32, height: 32)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                MolanPalette.hapticLight()
                                player.play(song: track.song, inList: downloads.tracks.map(\.song))
                            }
                            Divider().padding(.leading, 80)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, player.currentSong == nil ? 28 : 96)
        }
        .background(MolanPalette.cream.ignoresSafeArea())
        .navigationTitle("已下载")
        .navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ActivityShareSheet(items: [url])
            }
        }
    }

    private func actionPill(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            MolanPalette.hapticLight()
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolanPalette.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 资料库二级页：喜爱的歌曲 / 最近播放

private struct SimpleSongListPage: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    let title: String
    let songs: [SongItem]
    let emptyTip: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !songs.isEmpty {
                    HStack(spacing: 12) {
                        Button {
                            MolanPalette.hapticLight()
                            if let first = songs.first {
                                player.repeatMode = .listLoop
                                player.play(song: first, inList: songs)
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

                        Button {
                            MolanPalette.hapticLight()
                            let shuffled = songs.shuffled()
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
                    }
                    .padding(.horizontal, 20)
                }

                if songs.isEmpty {
                    Text(emptyTip)
                        .font(.subheadline)
                        .foregroundStyle(MolanPalette.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                        .padding(.horizontal, 28)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(songs) { song in
                            AppleMusicSongRow(
                                song: song,
                                isCurrent: player.currentSong?.id == song.id,
                                isDownloaded: downloads.isDownloaded(song),
                                isDownloading: downloads.isDownloading(song),
                                onPlay: {
                                    MolanPalette.hapticLight()
                                    player.play(song: song, inList: songs)
                                },
                                onQuickDownload: { downloads.download(song: song) },
                                onChooseQuality: { downloads.download(song: song) }
                            )
                            Divider().padding(.leading, 80)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, player.currentSong == nil ? 28 : 96)
        }
        .background(MolanPalette.cream.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
    }
}

/// 系统分享表（导出 FLAC / MP3）
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
