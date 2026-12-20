import SwiftUI

/// 仿 Apple Music「主页（Listen Now）」
struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore
    @EnvironmentObject private var cache: MediaCacheManager
    @EnvironmentObject private var settings: AppSettingsStore

    let onQuickSearch: (String) -> Void

    private struct FeaturedCard: Identifiable {
        let id = UUID()
        let eyebrow: String
        let title: String
        let subtitle: String
        let keyword: String
        let colors: [Color]
        let symbol: String
    }

    private let featuredCards: [FeaturedCard] = [
        FeaturedCard(
            eyebrow: "为你精选",
            title: "华语流行精选",
            subtitle: "无损直连 · 热门单曲即点即听",
            keyword: "周杰伦",
            colors: [Color(red: 0.98, green: 0.22, blue: 0.34), Color(red: 0.62, green: 0.09, blue: 0.28)],
            symbol: "music.mic"
        ),
        FeaturedCard(
            eyebrow: "新歌热播",
            title: "青春流行电台",
            subtitle: "支持 QMCv2 无损实时解密",
            keyword: "王俊凯 那页夏天",
            colors: [Color(red: 0.16, green: 0.48, blue: 0.96), Color(red: 0.10, green: 0.22, blue: 0.56)],
            symbol: "sparkles"
        ),
        FeaturedCard(
            eyebrow: "经典回响",
            title: "粤语黄金年代",
            subtitle: "陈奕迅、张国荣与香港记忆",
            keyword: "陈奕迅",
            colors: [Color(red: 0.95, green: 0.45, blue: 0.16), Color(red: 0.60, green: 0.16, blue: 0.12)],
            symbol: "guitars.fill"
        ),
        FeaturedCard(
            eyebrow: "深夜节奏",
            title: "R&B 灵魂律动",
            subtitle: "陶喆、方大同与松弛节拍",
            keyword: "陶喆",
            colors: [Color(red: 0.48, green: 0.22, blue: 0.88), Color(red: 0.20, green: 0.10, blue: 0.45)],
            symbol: "waveform"
        )
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    // 1. Apple Music 标志性「为你精选」大卡片横向滑动
                    VStack(alignment: .leading, spacing: 12) {
                        Text("为你精选")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(MolanPalette.ink)
                            .padding(.horizontal, 20)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(featuredCards) { card in
                                    Button {
                                        MolanPalette.hapticLight()
                                        onQuickSearch(card.keyword)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(card.eyebrow)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(MolanPalette.muted)
                                                .tracking(0.5)

                                            ZStack(alignment: .bottomLeading) {
                                                LinearGradient(
                                                    colors: card.colors,
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                )
                                                Image(systemName: card.symbol)
                                                    .font(.system(size: 72, weight: .bold))
                                                    .foregroundStyle(.white.opacity(0.16))
                                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                                    .padding(18)

                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text(card.title)
                                                        .font(.title3.weight(.bold))
                                                        .foregroundStyle(.white)
                                                    Text(card.subtitle)
                                                        .font(.caption)
                                                        .foregroundStyle(.white.opacity(0.86))
                                                        .lineLimit(1)
                                                }
                                                .padding(16)
                                            }
                                            .frame(width: 248, height: 158)
                                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                            .shadow(color: card.colors[0].opacity(0.24), radius: 10, y: 5)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }

                    // 2. 最近播放横向大封面栏（如有历史）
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

                    // 3. 离线与智能缓存快览卡（简洁直观）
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
                                    settings.showToast("去搜索页下载喜欢的歌曲吧")
                                }
                            }

                            quickStatBox(
                                icon: "bolt.circle.fill",
                                title: "秒播缓存",
                                value: "\(cache.usage.audioCount) 首",
                                caption: "\(cache.usage.formattedTotal) / \(cache.maxCacheLimit.label)"
                            ) {
                                settings.showToast("可在「设置」自由调整上限与清理缓存")
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    // 4. 热门艺人快速入口
                    VStack(alignment: .leading, spacing: 12) {
                        Text("热门艺人")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(MolanPalette.ink)

                        let artists = ["周杰伦", "王俊凯", "陈奕迅", "林俊杰", "邓紫棋", "毛不易", "陶喆", "方大同"]
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 10)], spacing: 10) {
                            ForEach(artists, id: \.self) { name in
                                Button {
                                    MolanPalette.hapticLight()
                                    onQuickSearch(name)
                                } label: {
                                    Text(name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(MolanPalette.ink)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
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
