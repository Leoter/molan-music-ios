import SwiftUI

/// 悬浮在原生 TabBar 上方的家族风圆角迷你播放条
struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerManager
    let onExpand: () -> Void

    var body: some View {
        if let song = player.currentSong {
            HStack(spacing: 12) {
                CachedArtworkView(urlString: song.coverURL, size: 42, cornerRadius: 11)

                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.ink)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if let resolved = player.currentResolved {
                            Text(resolved.fromCache ? "缓存" : resolved.actualQuality.shortBadge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(MolanPalette.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(MolanPalette.mint, in: Capsule())
                        }
                        Text(song.artist)
                            .font(.caption)
                            .foregroundStyle(MolanPalette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                Button {
                    MolanPalette.hapticLight()
                    player.togglePlayPause()
                } label: {
                    if player.isLoading {
                        ProgressView()
                            .tint(MolanPalette.green)
                            .frame(width: 34, height: 34)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.body.weight(.bold))
                            .foregroundStyle(MolanPalette.onGreen)
                            .frame(width: 36, height: 36)
                            .background(MolanPalette.green, in: Circle())
                    }
                }
                .buttonStyle(.plain)

                Button {
                    MolanPalette.hapticLight()
                    player.playNext(userInitiated: true)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.ink)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(MolanPalette.green.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 14, y: 5)
            .contentShape(Rectangle())
            .onTapGesture(perform: onExpand)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }
}

/// 沉浸式全屏播放页（暖纸白/深松柏极简风，点击封面无缝切 LRC 滚动歌词）
struct PlayerSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadStore

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var isDragging = false
    @State private var dragValue: Double = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let song = player.currentSong {
                    // 顶部轻拖条 + 平台/音质/后端透明状态胶囊
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MolanPalette.ink)
                                .frame(width: 36, height: 36)
                                .background(MolanPalette.sand.opacity(0.7), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        if let resolved = player.currentResolved {
                            HStack(spacing: 6) {
                                Image(systemName: resolved.fromCache ? "bolt.fill" : "antenna.radiowaves.left.and.right")
                                    .font(.caption2)
                                Text("\(resolved.actualQuality.shortBadge) · \(resolved.backendName)")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(MolanPalette.green)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(MolanPalette.mint, in: Capsule())
                        }

                        Spacer()

                        Button {
                            MolanPalette.hapticLight()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showLyrics.toggle()
                            }
                        } label: {
                            Text(showLyrics ? "封面" : "歌词")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(showLyrics ? MolanPalette.onGreen : MolanPalette.green)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(showLyrics ? MolanPalette.green : MolanPalette.sand.opacity(0.7), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    // 中央主视觉区：封面 / 实时滚动歌词
                    if showLyrics {
                        lyricsView
                    } else {
                        artworkStage(song: song)
                    }

                    // 歌名 + 收藏 + 下载
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(song.title)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(MolanPalette.ink)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                PlatformBadge(platform: song.platform)
                                Text(song.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(MolanPalette.muted)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()

                        Button {
                            player.toggleFavorite(song)
                        } label: {
                            Image(systemName: player.isFavorite(song) ? "heart.fill" : "heart")
                                .font(.title3)
                                .foregroundStyle(player.isFavorite(song) ? MolanPalette.crimson : MolanPalette.muted)
                                .frame(width: 40, height: 40)
                                .background(MolanPalette.surface, in: Circle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticLight()
                            downloads.download(song: song)
                        } label: {
                            Image(systemName: downloads.isDownloaded(song) ? "checkmark.circle.fill" : "arrow.down.circle")
                                .font(.title3)
                                .foregroundStyle(downloads.isDownloaded(song) ? MolanPalette.green : MolanPalette.ink)
                                .frame(width: 40, height: 40)
                                .background(MolanPalette.surface, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    // 进度滑块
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
                        .tint(MolanPalette.green)

                        HStack {
                            Text(formatTime(isDragging ? dragValue : player.currentTime))
                            Spacer()
                            Text(formatTime(player.duration))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(MolanPalette.muted)
                    }

                    // 播放主控制栏
                    HStack(spacing: 28) {
                        Button {
                            MolanPalette.hapticLight()
                            player.repeatMode = player.repeatMode.next
                        } label: {
                            Image(systemName: player.repeatMode.icon)
                                .font(.title3)
                                .foregroundStyle(MolanPalette.muted)
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticLight()
                            player.playPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title2)
                                .foregroundStyle(MolanPalette.ink)
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticMedium()
                            player.togglePlayPause()
                        } label: {
                            Group {
                                if player.isLoading {
                                    ProgressView().tint(MolanPalette.onGreen)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.title.weight(.bold))
                                        .foregroundStyle(MolanPalette.onGreen)
                                }
                            }
                            .frame(width: 68, height: 68)
                            .background(MolanPalette.green, in: Circle())
                            .shadow(color: MolanPalette.green.opacity(0.28), radius: 12, y: 5)
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticLight()
                            player.playNext(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title2)
                                .foregroundStyle(MolanPalette.ink)
                        }
                        .buttonStyle(.plain)

                        Button {
                            MolanPalette.hapticLight()
                            showQueue = true
                        } label: {
                            Image(systemName: "list.bullet")
                                .font(.title3)
                                .foregroundStyle(MolanPalette.muted)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MolanPalette.cream.ignoresSafeArea())
            .sheet(isPresented: $showQueue) {
                queueSheet
            }
        }
    }

    private func artworkStage(song: SongItem) -> some View {
        VStack(spacing: 14) {
            Spacer(minLength: 4)
            CachedArtworkView(urlString: song.coverURL, size: 268, cornerRadius: 30)
                .shadow(color: Color.black.opacity(0.12), radius: 22, y: 10)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showLyrics = true }
                }

            if !player.lyrics.isEmpty, player.currentLyricIndex < player.lyrics.count {
                Text(player.lyrics[player.currentLyricIndex].text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MolanPalette.green)
                    .lineLimit(1)
                    .padding(.top, 4)
            }
            Spacer(minLength: 4)
        }
    }

    private var lyricsView: some View {
        Group {
            if player.lyrics.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "quote.bubble")
                        .font(.largeTitle)
                        .foregroundStyle(MolanPalette.green)
                    Text("暂无滚动歌词")
                        .font(.headline)
                        .foregroundStyle(MolanPalette.ink)
                    Spacer()
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 16) {
                            ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { idx, line in
                                let active = idx == player.currentLyricIndex
                                VStack(spacing: 4) {
                                    Text(line.text)
                                        .font(active ? .title3.weight(.bold) : .body)
                                        .foregroundStyle(active ? MolanPalette.green : MolanPalette.muted)
                                    if let trans = line.translation, !trans.isEmpty {
                                        Text(trans)
                                            .font(.caption)
                                            .foregroundStyle(MolanPalette.muted.opacity(0.85))
                                    }
                                }
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .id(idx)
                                .onTapGesture {
                                    player.seek(to: line.time)
                                }
                            }
                        }
                        .padding(.vertical, 40)
                    }
                    .onChange(of: player.currentLyricIndex) { newIdx in
                        withAnimation(.easeInOut(duration: 0.28)) {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .molanCard(cornerRadius: 24, padding: 16)
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(player.queue) { song in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(player.currentSong?.id == song.id ? MolanPalette.green : MolanPalette.ink)
                            Text(song.artist)
                                .font(.caption)
                                .foregroundStyle(MolanPalette.muted)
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
            .navigationTitle("播放队列（\(player.queue.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showQueue = false }
                }
            }
        }
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
