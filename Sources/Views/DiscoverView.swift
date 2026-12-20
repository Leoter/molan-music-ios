import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var cache: MediaCacheManager

    @State private var query = ""
    @State private var selectedPlatform: MusicPlatform? = nil
    @State private var results: [SongItem] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var qualitySheetSong: SongItem?
    @FocusState private var searchFocused: Bool

    private let hotKeywords = ["周杰伦", "陈奕迅", "林俊杰", "邓紫棋", "毛不易", "陶喆", "告五人", "方大同"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MolanHeading(
                        eyebrow: "MOLAN / LITE",
                        title: "墨澜音乐",
                        subtitle: "多平台聚合，点开即听。"
                    )

                    searchBar
                    platformFilterRow

                    if !hasSearched && results.isEmpty {
                        statusHeroCard
                        quickKeywordsSection
                    } else if isSearching {
                        loadingCard
                    } else if results.isEmpty {
                        emptyResultCard
                    } else {
                        resultsSection
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, player.currentSong == nil ? 28 : 104)
            }
            .background(MolanPalette.cream.ignoresSafeArea())
            .navigationBarHidden(true)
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
    }

    // MARK: - 搜索栏（暖沙大圆角，交互一步直达）

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolanPalette.green)

            TextField("搜歌名、歌手或专辑…", text: $query)
                .font(.body)
                .foregroundStyle(MolanPalette.ink)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { triggerSearch() }

            if !query.isEmpty {
                Button {
                    query = ""
                    results = []
                    hasSearched = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(MolanPalette.muted)
                }
                .buttonStyle(.plain)
            }

            Button {
                triggerSearch()
            } label: {
                Text("搜索")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MolanPalette.onGreen)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(MolanPalette.green, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(MolanPalette.border, lineWidth: 1)
        )
    }

    // MARK: - 平台筛选胶囊

    private var platformFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                MolanChipButton(title: "全部聚合", icon: "sparkles", selected: selectedPlatform == nil) {
                    selectedPlatform = nil
                    if hasSearched { triggerSearch() }
                }
                ForEach(MusicPlatform.searchablePlatforms) { p in
                    MolanChipButton(title: p.displayName, selected: selectedPlatform == p) {
                        selectedPlatform = p
                        if hasSearched { triggerSearch() }
                    }
                }
            }
        }
    }

    // MARK: - 家族式薄荷绿主视觉状态卡片

    private var statusHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("无需登录 · 纯净音源就绪")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(MolanPalette.ink)
                    Text("首选 \(settings.playQuality.displayName)，播过的歌自动写入缓存秒开。")
                        .font(.subheadline)
                        .foregroundStyle(MolanPalette.muted)
                }
                Spacer(minLength: 10)
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(MolanPalette.green)
            }

            HStack(spacing: 10) {
                metricPill(
                    title: "音频缓存",
                    value: "\(cache.usage.audioCount) 首 · \(cache.usage.formattedAudio)"
                )
                metricPill(
                    title: "已下载",
                    value: "\(downloads.tracks.count) 首"
                )
                metricPill(
                    title: "扩展脚本",
                    value: "\(settings.customScripts.filter(\.isEnabled).count) 个"
                )
            }
        }
        .molanHeroCard()
    }

    private func metricPill(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(MolanPalette.muted)
            Text(value)
                .font(.caption.weight(.bold))
                .foregroundStyle(MolanPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(MolanPalette.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 快捷热词卡片

    private var quickKeywordsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("试试搜索")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolanPalette.muted)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                ForEach(hotKeywords, id: \.self) { word in
                    Button {
                        MolanPalette.hapticLight()
                        query = word
                        triggerSearch()
                    } label: {
                        Text(word)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(MolanPalette.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .strokeBorder(MolanPalette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 加载与空态

    private var loadingCard: some View {
        HStack(spacing: 14) {
            ProgressView()
                .tint(MolanPalette.green)
            VStack(alignment: .leading, spacing: 3) {
                Text("正在多平台搜歌…")
                    .font(.headline)
                    .foregroundStyle(MolanPalette.ink)
                Text(selectedPlatform?.displayName ?? "QQ / 酷我 / 酷狗 / 咪咕 / 网易 并发检索")
                    .font(.caption)
                    .foregroundStyle(MolanPalette.muted)
            }
            Spacer()
        }
        .molanCard()
    }

    private var emptyResultCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.largeTitle)
                .foregroundStyle(MolanPalette.green)
            Text("没有找到相关歌曲")
                .font(.headline)
                .foregroundStyle(MolanPalette.ink)
            Text("试试换个关键词，或者切换到其他音乐平台。")
                .font(.subheadline)
                .foregroundStyle(MolanPalette.muted)
        }
        .frame(maxWidth: .infinity)
        .molanCard(padding: 28)
    }

    // MARK: - 搜索结果列表

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("找到 \(results.count) 首")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MolanPalette.muted)
                Spacer()
                Button {
                    MolanPalette.hapticLight()
                    if let first = results.first {
                        player.play(song: first, inList: results)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MolanPalette.green)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(MolanPalette.mint, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            LazyVStack(spacing: 10) {
                ForEach(results) { song in
                    SongRowCard(
                        song: song,
                        isCurrent: player.currentSong?.id == song.id,
                        isDownloaded: downloads.isDownloaded(song),
                        isDownloading: downloads.isDownloading(song),
                        onPlay: {
                            MolanPalette.hapticLight()
                            player.play(song: song, inList: results)
                        },
                        onQuickDownload: {
                            MolanPalette.hapticLight()
                            downloads.download(song: song)
                        },
                        onChooseQuality: {
                            qualitySheetSong = song
                        }
                    )
                }
            }
        }
    }

    private func triggerSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchFocused = false
        hasSearched = true
        isSearching = true

        let targetPlatform = selectedPlatform
        Task {
            let found = await MusicSearchService.shared.search(keyword: trimmed, platform: targetPlatform, limit: 24)
            await MainActor.run {
                self.results = found
                self.isSearching = false
            }
        }
    }
}

/// 家族式歌曲单行圆角白卡（点击即播，一键下载，长按选音质/收藏/入队）
struct SongRowCard: View {
    @EnvironmentObject private var player: AudioPlayerManager

    let song: SongItem
    let isCurrent: Bool
    let isDownloaded: Bool
    let isDownloading: Bool
    let onPlay: () -> Void
    let onQuickDownload: () -> Void
    let onChooseQuality: () -> Void

    var body: some View {
        HStack(spacing: 13) {
            CachedArtworkView(urlString: song.coverURL, size: 50, cornerRadius: 13)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(song.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isCurrent ? MolanPalette.green : MolanPalette.ink)
                        .lineLimit(1)
                    if isCurrent {
                        Image(systemName: "waveform")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MolanPalette.green)
                    }
                }

                HStack(spacing: 6) {
                    PlatformBadge(platform: song.platform)
                    Text(song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isDownloading {
                ProgressView()
                    .tint(MolanPalette.green)
                    .frame(width: 34, height: 34)
            } else {
                Button(action: onQuickDownload) {
                    Image(systemName: isDownloaded ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(.title3)
                        .foregroundStyle(isDownloaded ? MolanPalette.green : MolanPalette.muted)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .molanCard(cornerRadius: 20, padding: 13)
        .contextMenu {
            Button { onPlay() } label: {
                Label("立即播放", systemImage: "play.fill")
            }
            Button { player.addToQueue(song) } label: {
                Label("加入播放队列", systemImage: "text.badge.plus")
            }
            Button { player.toggleFavorite(song) } label: {
                Label(player.isFavorite(song) ? "取消收藏" : "收藏歌曲", systemImage: player.isFavorite(song) ? "heart.slash" : "heart")
            }
            Button { onChooseQuality() } label: {
                Label("选择音质下载…", systemImage: "arrow.down.circle")
            }
        }
    }
}
