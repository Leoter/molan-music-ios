import SwiftUI

struct LibraryView: View {
    enum Segment: String, CaseIterable, Identifiable {
        case downloads = "已下载"
        case favorites = "我的收藏"
        case recents = "最近播放"
        var id: String { rawValue }
    }

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var segment: Segment = .downloads
    @State private var shareFileURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MolanHeading(
                        eyebrow: "MOLAN / LIBRARY",
                        title: "我的曲库",
                        subtitle: "离线音乐、收藏和最近听过的歌。"
                    )

                    segmentPicker

                    switch segment {
                    case .downloads:
                        downloadsSection
                    case .favorites:
                        favoritesSection
                    case .recents:
                        recentsSection
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, player.currentSong == nil ? 28 : 104)
            }
            .background(MolanPalette.cream.ignoresSafeArea())
            .navigationBarHidden(true)
            .sheet(isPresented: Binding(
                get: { shareFileURL != nil },
                set: { if !$0 { shareFileURL = nil } }
            )) {
                if let url = shareFileURL {
                    ActivityShareSheet(items: [url])
                }
            }
        }
    }

    private var segmentPicker: some View {
        HStack(spacing: 8) {
            ForEach(Segment.allCases) { item in
                MolanChipButton(title: item.rawValue, selected: segment == item) {
                    segment = item
                }
            }
            Spacer()
        }
    }

    // MARK: - 已下载离线曲库

    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 正在下载中的任务
            if !downloads.activeTasks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("正在下载 · \(downloads.activeTasks.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)
                    ForEach(downloads.activeTasks) { task in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(task.song.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MolanPalette.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(Int(task.progress * 100))%")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(MolanPalette.green)
                            }
                            ProgressView(value: task.progress, total: 1)
                                .tint(MolanPalette.green)
                            Text(task.statusText)
                                .font(.caption2)
                                .foregroundStyle(MolanPalette.muted)
                        }
                        .molanCard(cornerRadius: 18, padding: 14)
                    }
                }
            }

            // 离线曲库概览卡
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("离线已存 \(downloads.tracks.count) 首")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(MolanPalette.ink)
                        Text("占用 \(downloads.formattedTotalSize) · 可在系统「文件」App 直接导出")
                            .font(.caption)
                            .foregroundStyle(MolanPalette.muted)
                    }
                    Spacer()
                }

                if !downloads.tracks.isEmpty {
                    Button {
                        MolanPalette.hapticLight()
                        let list = downloads.tracks.map(\.song)
                        if let first = list.first {
                            player.play(song: first, inList: list)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                            Text("播放全部离线音乐")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MolanPrimaryButtonStyle())
                }
            }
            .molanHeroCard()

            if downloads.tracks.isEmpty {
                emptyBox(
                    icon: "arrow.down.circle",
                    title: "还没有离线歌曲",
                    subtitle: "在「发现」搜一首歌，点击右侧下载按钮即可永久保存到本地。"
                )
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(downloads.tracks) { track in
                        HStack(spacing: 13) {
                            CachedArtworkView(urlString: track.song.coverURL, size: 50, cornerRadius: 13)

                            VStack(alignment: .leading, spacing: 5) {
                                Text(track.song.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(player.currentSong?.id == track.song.id ? MolanPalette.green : MolanPalette.ink)
                                    .lineLimit(1)

                                HStack(spacing: 6) {
                                    Text(track.quality.shortBadge)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(MolanPalette.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(MolanPalette.mint, in: Capsule())
                                    Text("\(track.song.artist) · \(track.formattedSize)")
                                        .font(.caption)
                                        .foregroundStyle(MolanPalette.muted)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 4)

                            Button {
                                MolanPalette.hapticLight()
                                shareFileURL = track.localURL
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MolanPalette.green)
                                    .frame(width: 34, height: 34)
                                    .background(MolanPalette.sand.opacity(0.65), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            MolanPalette.hapticLight()
                            player.play(song: track.song, inList: downloads.tracks.map(\.song))
                        }
                        .molanCard(cornerRadius: 20, padding: 13)
                        .contextMenu {
                            Button {
                                shareFileURL = track.localURL
                            } label: {
                                Label("导出 / 分享音频文件", systemImage: "square.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                downloads.deleteTrack(track)
                                settings.showToast("已删除离线文件")
                            } label: {
                                Label("删除离线文件", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 收藏列表

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if player.favorites.isEmpty {
                emptyBox(
                    icon: "heart",
                    title: "还没有收藏的歌",
                    subtitle: "播放时点一下爱心，喜欢的歌就会安静待在这里。"
                )
            } else {
                HStack {
                    Text("已收藏 · \(player.favorites.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)
                    Spacer()
                    Button {
                        if let first = player.favorites.first {
                            player.play(song: first, inList: player.favorites)
                        }
                    } label: {
                        Label("全部播放", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MolanPalette.green)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(MolanPalette.mint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                LazyVStack(spacing: 10) {
                    ForEach(player.favorites) { song in
                        SongRowCard(
                            song: song,
                            isCurrent: player.currentSong?.id == song.id,
                            isDownloaded: downloads.isDownloaded(song),
                            isDownloading: downloads.isDownloading(song),
                            onPlay: { player.play(song: song, inList: player.favorites) },
                            onQuickDownload: { downloads.download(song: song) },
                            onChooseQuality: { downloads.download(song: song) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - 最近播放

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if player.recents.isEmpty {
                emptyBox(
                    icon: "clock",
                    title: "最近还没有听歌记录",
                    subtitle: "听过的歌会自动缓存，下次点开秒播不耗流量。"
                )
            } else {
                HStack {
                    Text("最近播放 · \(player.recents.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)
                    Spacer()
                    Button {
                        player.clearRecents()
                        settings.showToast("已清空最近播放记录")
                    } label: {
                        Text("清空记录")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MolanPalette.muted)
                    }
                    .buttonStyle(.plain)
                }

                LazyVStack(spacing: 10) {
                    ForEach(player.recents) { song in
                        SongRowCard(
                            song: song,
                            isCurrent: player.currentSong?.id == song.id,
                            isDownloaded: downloads.isDownloaded(song),
                            isDownloading: downloads.isDownloading(song),
                            onPlay: { player.play(song: song, inList: player.recents) },
                            onQuickDownload: { downloads.download(song: song) },
                            onChooseQuality: { downloads.download(song: song) }
                        )
                    }
                }
            }
        }
    }

    private func emptyBox(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(MolanPalette.green)
            Text(title)
                .font(.headline)
                .foregroundStyle(MolanPalette.ink)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(MolanPalette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .molanCard(padding: 28)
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
