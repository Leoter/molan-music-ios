import SwiftUI

/// 仿 Apple Music「搜索」页
/// - 系统原生 `.searchable` 导航栏搜索框 + 平台胶囊筛选
/// - 未搜索时展示 Apple Music 标志性 2 列彩色渐变分类卡片墙
/// - 搜索结果采用 Apple Music 精致紧凑单行排版（48×48 圆角封面 + 细分割线 + ••• 操作菜单）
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

    private struct BrowseCategory: Identifiable {
        let id = UUID()
        let title: String
        let keyword: String
        let colors: [Color]
    }

    private let browseCategories: [BrowseCategory] = [
        BrowseCategory(title: "华语流行", keyword: "周杰伦", colors: [Color(red: 0.98, green: 0.22, blue: 0.34), Color(red: 0.80, green: 0.10, blue: 0.25)]),
        BrowseCategory(title: "青春热歌", keyword: "王俊凯 那页夏天", colors: [Color(red: 0.16, green: 0.52, blue: 0.98), Color(red: 0.10, green: 0.30, blue: 0.72)]),
        BrowseCategory(title: "粤语经典", keyword: "陈奕迅", colors: [Color(red: 0.95, green: 0.48, blue: 0.14), Color(red: 0.75, green: 0.22, blue: 0.12)]),
        BrowseCategory(title: "R&B 灵魂", keyword: "陶喆", colors: [Color(red: 0.52, green: 0.24, blue: 0.90), Color(red: 0.30, green: 0.12, blue: 0.62)]),
        BrowseCategory(title: "实力女声", keyword: "邓紫棋", colors: [Color(red: 0.92, green: 0.20, blue: 0.58), Color(red: 0.58, green: 0.10, blue: 0.42)]),
        BrowseCategory(title: "治愈民谣", keyword: "毛不易", colors: [Color(red: 0.14, green: 0.66, blue: 0.52), Color(red: 0.08, green: 0.40, blue: 0.36)]),
        BrowseCategory(title: "乐团现场", keyword: "告五人", colors: [Color(red: 0.22, green: 0.32, blue: 0.56), Color(red: 0.12, green: 0.16, blue: 0.30)]),
        BrowseCategory(title: "欧美金曲", keyword: "Taylor Swift", colors: [Color(red: 0.82, green: 0.32, blue: 0.26), Color(red: 0.48, green: 0.14, blue: 0.18)])
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    platformFilterRow

                    if !hasSearched && results.isEmpty {
                        browseCategoriesGrid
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
                            Text("请尝试更换关键词或切换上方音乐平台。")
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
            .onSubmit(of: .search) {
                triggerSearch()
            }
            .onChange(of: query) { newValue in
                if newValue.isEmpty {
                    results = []
                    hasSearched = false
                }
            }
            .onAppear {
                let trimmed = externalQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                query = trimmed
                externalQuery = ""
                triggerSearch()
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
                    if hasSearched { triggerSearch() }
                }
                ForEach(MusicPlatform.searchablePlatforms) { p in
                    MolanChipButton(title: p.displayName, selected: selectedPlatform == p) {
                        selectedPlatform = p
                        if hasSearched { triggerSearch() }
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var browseCategoriesGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("浏览类别")
                .font(.title3.weight(.bold))
                .foregroundStyle(MolanPalette.ink)
                .padding(.horizontal, 20)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(browseCategories) { cat in
                    Button {
                        MolanPalette.hapticLight()
                        query = cat.keyword
                        triggerSearch()
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: cat.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            Text(cat.title)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(14)
                        }
                        .frame(height: 98)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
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
