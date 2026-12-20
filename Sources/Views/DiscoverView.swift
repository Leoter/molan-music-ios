import SwiftUI

/// 仿 Apple Music「搜索」页
/// - 彻底移除写死的「浏览类别」假卡片，未搜索时直接展示各平台实时「首页推荐歌单」双列大封面墙
/// - 保留顶部平台切换胶囊（全部 / QQ / 网易云 / 酷我 / 酷狗 / 咪咕），搜歌与刷推荐歌单均实时切换
struct DiscoverView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var settings: AppSettingsStore

    @Binding var externalQuery: String
    @State private var query = ""
    @State private var selectedPlatform: MusicPlatform? = nil
    @State private var results: [SongItem] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var qualitySheetSong: SongItem?

    @State private var playlists: [RecommendedPlaylist] = []
    @State private var isLoadingPlaylists = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    platformFilterRow

                    if !hasSearched && results.isEmpty {
                        recommendedPlaylistsGrid
                    } else if isSearching {
                        HStack(spacing: 12) {
                            ProgressView().tint(MolanPalette.accent)
                            Text("正在搜索 \(selectedPlatform?.displayName ?? "全平台")…")
                                .font(.subheadline)
                                .foregroundStyle(MolanPalette.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else if results.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.largeTitle)
                                .foregroundStyle(MolanPalette.muted)
                            Text("无搜索结果")
                                .font(.headline)
                                .foregroundStyle(MolanPalette.ink)
                            Text("请尝试更换关键词或切换上方平台。")
                                .font(.subheadline)
                                .foregroundStyle(MolanPalette.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 54)
                    } else {
                        resultsListView
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, player.currentSong == nil ? 28 : 96)
            }
            .background(MolanPalette.cream.ignoresSafeArea())
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "艺人、歌曲、专辑以及更多")
            .refreshable {
                if hasSearched {
                    triggerSearch()
                } else {
                    await loadRecommendedPlaylists(force: true)
                }
            }
            .onSubmit(of: .search) {
                triggerSearch()
            }
            .onAppear {
                let trimmed = externalQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    query = trimmed
                    externalQuery = ""
                    triggerSearch()
                } else if playlists.isEmpty {
                    Task { await loadRecommendedPlaylists(force: false) }
                }
            }
            .onChange(of: query) { newValue in
                if newValue.isEmpty {
                    results = []
                    hasSearched = false
                    if playlists.isEmpty {
                        Task { await loadRecommendedPlaylists(force: false) }
                    }
                }
            }
            .onChange(of: externalQuery) { incoming in
                let trimmed = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                query = trimmed
                externalQuery = ""
                triggerSearch()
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
    }

    private var platformFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                MolanChipButton(title: "全部", selected: selectedPlatform == nil) {
                    selectedPlatform = nil
                    if hasSearched {
                        triggerSearch()
                    } else {
                        Task { await loadRecommendedPlaylists(force: false) }
                    }
                }
                ForEach(MusicPlatform.searchablePlatforms) { p in
                    MolanChipButton(title: p.displayName, selected: selectedPlatform == p) {
                        selectedPlatform = p
                        if hasSearched {
                            triggerSearch()
                        } else {
                            Task { await loadRecommendedPlaylists(force: false) }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - 真实各平台首页推荐歌单双列封面墙（替代写死的浏览类别）

    private var recommendedPlaylistsGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(selectedPlatform == nil ? "各平台推荐歌单" : "\(selectedPlatform!.displayName)推荐歌单")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(MolanPalette.ink)
                Spacer()
                if isLoadingPlaylists {
                    ProgressView()
                        .scaleEffect(0.8)
                        .tint(MolanPalette.accent)
                }
            }
            .padding(.horizontal, 20)

            if isLoadingPlaylists && playlists.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().tint(MolanPalette.accent)
                    Text("正在拉取各平台实时推荐歌单…")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else if playlists.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.largeTitle)
                        .foregroundStyle(MolanPalette.muted)
                    Text(selectedPlatform == .mg ? "咪咕暂未开放免登录推荐歌单" : "暂未获取到推荐歌单")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MolanPalette.ink)
                    Text("你可以切到「全部」/ QQ / 网易云 / 酷我 / 酷狗，或直接在上方输入歌名搜索。")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .padding(.horizontal, 28)
            } else {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                    spacing: 20
                ) {
                    ForEach(playlists) { pl in
                        NavigationLink {
                            PlaylistDetailView(playlist: pl)
                        } label: {
                            PlaylistGridCard(playlist: pl)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var resultsListView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("最佳结果 · \(results.count) 首")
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
                        .foregroundStyle(MolanPalette.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)

            LazyVStack(spacing: 0) {
                ForEach(results) { song in
                    AppleMusicSongRow(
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
                    Divider()
                        .padding(.leading, 80)
                }
            }
        }
    }

    private func loadRecommendedPlaylists(force: Bool) async {
        let target = selectedPlatform
        isLoadingPlaylists = true
        var list = await PlaylistService.shared.fetchRecommended(platform: target, forceRefresh: force)
        // 在「全部」或「网易云」视图下，把「每日推荐」固定置顶在第一位
        if target == nil || target == .wy {
            list.insert(PlaylistService.makeDailyRecommendPlaylist(), at: 0)
        }
        await MainActor.run {
            if self.selectedPlatform == target {
                self.playlists = list
                self.isLoadingPlaylists = false
            }
        }
    }

    private func triggerSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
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

/// 仿 Apple Music 标志性紧凑单行歌曲列表项
struct AppleMusicSongRow: View {
    @EnvironmentObject private var player: AudioPlayerManager

    let song: SongItem
    let isCurrent: Bool
    let isDownloaded: Bool
    let isDownloading: Bool
    let onPlay: () -> Void
    let onQuickDownload: () -> Void
    let onChooseQuality: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                CachedArtworkView(urlString: song.coverURL, size: 48, cornerRadius: 8)
                if isCurrent {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.38))
                        .frame(width: 48, height: 48)
                    Image(systemName: "waveform")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.body)
                    .foregroundStyle(isCurrent ? MolanPalette.accent : MolanPalette.ink)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    PlatformBadge(platform: song.platform)
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(MolanPalette.muted)
                    }
                    Text(song.album.isEmpty ? song.artist : "\(song.artist) — \(song.album)")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isDownloading {
                ProgressView()
                    .tint(MolanPalette.accent)
                    .frame(width: 30, height: 30)
            } else {
                Menu {
                    Button { onPlay() } label: {
                        Label("立即播放", systemImage: "play")
                    }
                    Button { player.addToQueue(song) } label: {
                        Label("添加到待播队列", systemImage: "text.badge.plus")
                    }
                    Button { player.toggleFavorite(song) } label: {
                        Label(player.isFavorite(song) ? "取消喜爱" : "喜爱", systemImage: player.isFavorite(song) ? "heart.slash" : "heart")
                    }
                    Divider()
                    Button { onQuickDownload() } label: {
                        Label(isDownloaded ? "重新下载（默认音质）" : "下载到资料库", systemImage: "arrow.down.circle")
                    }
                    Button { onChooseQuality() } label: {
                        Label("选择音质下载…", systemImage: "dial.high")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
    }
}
