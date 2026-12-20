import SwiftUI
import MediaPlayer

/// 仿 Apple Music 标志性悬浮毛玻璃迷你播放条
struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerManager
    let onExpand: () -> Void

    var body: some View {
        if let song = player.currentSong {
            HStack(spacing: 12) {
                CachedArtworkView(urlString: song.coverURL, size: 40, cornerRadius: 8)
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.ink)
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.caption2)
                        .foregroundStyle(MolanPalette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    MolanPalette.hapticLight()
                    player.togglePlayPause()
                } label: {
                    if player.isLoading {
                        ProgressView()
                            .tint(MolanPalette.ink)
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .foregroundStyle(MolanPalette.ink)
                            .frame(width: 34, height: 34)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    MolanPalette.hapticLight()
                    player.playNext(userInitiated: true)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .foregroundStyle(MolanPalette.ink)
                        .frame(width: 30, height: 34)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
            .contentShape(Rectangle())
            .onTapGesture(perform: onExpand)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
}

/// 仿 Apple Music 沉浸式动态流体渐变全屏播放页
/// - 实时提取当前封面主色/辅色生成平滑流体暗背景
/// - 封面支持播放/暂停缩放呼吸动效与大投影
/// - 支持一键切换 Apple Music 标志性「大号左对齐加粗同步滚动歌词」模式
struct PlayerSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var isDragging = false
    @State private var dragValue: Double = 0
    @State private var primaryAmbient = Color(red: 0.34, green: 0.12, blue: 0.18)
    @State private var secondaryAmbient = Color(red: 0.11, green: 0.09, blue: 0.14)

    var body: some View {
        ZStack {
            // 1. Apple Music 沉浸式动态流体背景
            ambientBackground

            if let song = player.currentSong {
                VStack(spacing: 0) {
                    // 顶部 Apple Music 标准轻拖条
                    Capsule()
                        .fill(Color.white.opacity(0.38))
                        .frame(width: 38, height: 5)
                        .padding(.top, 10)
                        .padding(.bottom, showLyrics ? 14 : 20)
                        .onTapGesture { dismiss() }

                    if showLyrics {
                        // 歌词模式顶部紧凑封面条（Apple Music 标志性过渡）
                        compactHeader(song: song)
                            .padding(.bottom, 12)

                        appleMusicLyricsStage
                    } else {
                        // 封面模式主舞台（带播放/暂停呼吸缩放动效）
                        Spacer(minLength: 4)
                        CachedArtworkView(urlString: song.coverURL, size: 310, cornerRadius: 14)
                            .shadow(color: .black.opacity(player.isPlaying ? 0.48 : 0.24), radius: player.isPlaying ? 28 : 12, y: player.isPlaying ? 16 : 6)
                            .scaleEffect(player.isPlaying ? 1.0 : 0.84)
                            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: player.isPlaying)
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    showLyrics = true
                                }
                            }
                        Spacer(minLength: 14)

                        // 歌名 + 歌手 + 收藏/更多按钮
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(song.title)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(song.artist)
                                    .font(.body)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            }
                            Spacer()

                            Button {
                                player.toggleFavorite(song)
                            } label: {
                                Image(systemName: player.isFavorite(song) ? "star.fill" : "star")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(player.isFavorite(song) ? MolanPalette.accent : .white)
                                    .frame(width: 32, height: 32)
                                    .background(Color.white.opacity(0.16), in: Circle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                MolanPalette.hapticLight()
                                downloads.download(song: song)
                            } label: {
                                Image(systemName: downloads.isDownloaded(song) ? "checkmark" : "arrow.down")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                                    .background(Color.white.opacity(0.16), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.bottom, 14)
                    }

                    // 2. 进度滑块 + Apple Music 无损小徽章
                    progressSection
                        .padding(.top, showLyrics ? 10 : 0)

                    // 3. Apple Music 大号三键播放控制
                    HStack(spacing: 46) {
                        Button {
                            MolanPalette.hapticLight()
                            player.playPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticMedium()
                            player.togglePlayPause()
                        } label: {
                            Group {
                                if player.isLoading {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(1.25)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 42, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 56, height: 56)
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticLight()
                            player.playNext(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, showLyrics ? 14 : 24)

                    // 4. 底部经典三图标工具栏（歌词 / 循环模式 / 待播队列）
                    HStack {
                        Button {
                            MolanPalette.hapticLight()
                            withAnimation(.easeInOut(duration: 0.25)) {
                                showLyrics.toggle()
                            }
                        } label: {
                            Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                                .font(.title3)
                                .foregroundStyle(showLyrics ? Color.black : Color.white.opacity(0.85))
                                .frame(width: 40, height: 34)
                                .background(showLyrics ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            MolanPalette.hapticLight()
                            player.repeatMode = player.repeatMode.next
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: player.repeatMode.icon)
                                    .font(.subheadline.weight(.semibold))
                                Text(player.repeatMode.label)
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(.white.opacity(0.82))
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            MolanPalette.hapticLight()
                            showQueue = true
                        } label: {
                            Image(systemName: "list.bullet")
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 40, height: 34)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 16)
                }
                .padding(.horizontal, 26)
                .task(id: song.coverURL) {
                    await refreshAmbientColors(coverURL: song.coverURL)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showQueue) {
            queueSheet
        }
    }

    // MARK: - 动态封面取色流体背景

    private var ambientBackground: some View {
        ZStack {
            LinearGradient(
                colors: [primaryAmbient, secondaryAmbient, Color.black.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [primaryAmbient.opacity(0.75), Color.clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 360
            )
            Color.black.opacity(0.22)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.65), value: primaryAmbient)
    }

    private func compactHeader(song: SongItem) -> some View {
        HStack(spacing: 12) {
            CachedArtworkView(urlString: song.coverURL, size: 50, cornerRadius: 8)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.25)) { showLyrics = false }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.70))
                    .lineLimit(1)
            }
            Spacer()
            Button {
                player.toggleFavorite(song)
            } label: {
                Image(systemName: player.isFavorite(song) ? "star.fill" : "star")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(player.isFavorite(song) ? MolanPalette.accent : .white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Apple Music 经典大号左对齐滚动歌词

    private var appleMusicLyricsStage: some View {
        Group {
            if player.lyrics.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "quote.bubble")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.45))
                    Text("纯音乐或暂无歌词")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { idx, line in
                                let active = idx == player.currentLyricIndex
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(line.text)
                                        .font(.system(size: active ? 25 : 22, weight: .bold))
                                        .foregroundStyle(.white.opacity(active ? 1.0 : 0.36))
                                    if let trans = line.translation, !trans.isEmpty {
                                        Text(trans)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white.opacity(active ? 0.78 : 0.28))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .scaleEffect(active ? 1.0 : 0.97, anchor: .leading)
                                .animation(.easeOut(duration: 0.25), value: active)
                                .id(idx)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    MolanPalette.hapticLight()
                                    player.seek(to: line.time)
                                }
                            }
                        }
                        .padding(.vertical, 36)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white, location: 0.08),
                                .init(color: .white, location: 0.90),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onChange(of: player.currentLyricIndex) { newIdx in
                        withAnimation(.easeInOut(duration: 0.32)) {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 进度条 + 无损徽标

    private var progressSection: some View {
        VStack(spacing: 6) {
            let total = max(player.duration, 1)
            Slider(
                value: Binding(
                    get: { isDragging ? dragValue : min(player.currentTime, total) },
                    set: { dragValue = $0 }
                ),
                in: 0...total
            ) { editing in
                isDragging = editing
                if !editing {
                    player.seek(to: dragValue)
                }
            }
            .tint(.white)

            HStack {
                Text(formatTime(isDragging ? dragValue : player.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.66))

                Spacer()

                if let resolved = player.currentResolved {
                    let badgeLabel: String = {
                        if resolved.fromCache {
                            return "\(resolved.actualQuality.shortBadge) · 本地秒播"
                        }
                        return "\(resolved.actualQuality.shortBadge) · \(resolved.backendName)"
                    }()
                    LosslessBadgeView(label: badgeLabel, lightOnDark: true)
                }

                Spacer()

                Text("-\(formatTime(max(0, player.duration - (isDragging ? dragValue : player.currentTime))))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.66))
            }
        }
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(player.queue) { song in
                    HStack(spacing: 12) {
                        CachedArtworkView(urlString: song.coverURL, size: 42, cornerRadius: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(player.currentSong?.id == song.id ? MolanPalette.accent : MolanPalette.ink)
                                .lineLimit(1)
                            Text(song.artist)
                                .font(.caption)
                                .foregroundStyle(MolanPalette.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        PlatformBadge(platform: song.platform)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.play(song: song)
                        showQueue = false
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        player.removeFromQueue(player.queue[idx])
                    }
                }
            }
            .navigationTitle("待播清单（\(player.queue.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showQueue = false }
                }
            }
        }
    }

    private func refreshAmbientColors(coverURL: String?) async {
        guard let coverURL, !coverURL.isEmpty,
              let image = await MediaCacheManager.shared.loadArtwork(urlString: coverURL) else {
            primaryAmbient = Color(red: 0.36, green: 0.12, blue: 0.18)
            secondaryAmbient = Color(red: 0.10, green: 0.09, blue: 0.14)
            return
        }
        let extracted = image.extractAmbientColors()
        primaryAmbient = extracted.primary
        secondaryAmbient = extracted.secondary
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
