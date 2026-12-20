import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// 原生音频播放器核心
/// - 播放命中顺序：① 永久离线文件 → ② 音频盘缓存（零延迟秒开）→ ③ 墨澜引擎解析并后台静默写入盘缓存
/// - 完整支持后台播放、锁屏封面/进度条/切歌控制、LRC 实时滚动歌词、收藏与播放历史
@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    @Published private(set) var currentSong: SongItem?
    @Published private(set) var currentResolved: ResolvedAudio?
    @Published private(set) var queue: [SongItem] = []
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var currentLyricIndex: Int = 0
    @Published var repeatMode: RepeatMode = .listLoop

    @Published private(set) var favorites: [SongItem] = []
    @Published private(set) var recents: [SongItem] = []

    private var player: AVPlayer?
    private var streamProxy: AudioStreamProxy?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var playTask: Task<Void, Never>?
    private var wasPlayingBeforeInterruption = false

    private let favoritesFile = DownloadPaths.appSupportDirectory.appendingPathComponent("favorites.json")
    private let recentsFile = DownloadPaths.appSupportDirectory.appendingPathComponent("recents.json")

    private init() {
        loadLibraryState()
        configureAudioSession()
        configureAudioSessionObservers()
        configureRemoteCommands()
    }

    // MARK: - 播放控制

    func play(song: SongItem, inList list: [SongItem]? = nil) {
        if let list, !list.isEmpty {
            queue = list
        } else if !queue.contains(where: { $0.id == song.id }) {
            queue.insert(song, at: 0)
        }
        startPlayback(song: song)
    }

    func togglePlayPause() {
        guard let player else {
            if let song = currentSong { startPlayback(song: song) }
            return
        }
        // 以底层 AVPlayer 真实状态为准，避免被其他 App 抢占焦点后状态错位需点两次
        let actuallyPlaying = (player.timeControlStatus != .paused) && isPlaying
        if actuallyPlaying {
            player.pause()
            isPlaying = false
            wasPlayingBeforeInterruption = false
        } else {
            configureAudioSession()
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, max(duration, 1)))
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: cm)
        currentTime = clamped
        syncLyricIndex(for: clamped)
        updateNowPlayingInfo()
    }

    func playNext(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        if !userInitiated && repeatMode == .singleLoop, let currentSong {
            seek(to: 0)
            player?.play()
            isPlaying = true
            return
        }
        if repeatMode == .shuffle, queue.count > 1 {
            let pool = queue.filter { $0.id != currentSong?.id }
            if let pick = pool.randomElement() {
                startPlayback(song: pick)
                return
            }
        }
        if let currentSong, let idx = queue.firstIndex(where: { $0.id == currentSong.id }) {
            let nextIdx = (idx + 1) % queue.count
            startPlayback(song: queue[nextIdx])
        } else if let first = queue.first {
            startPlayback(song: first)
        }
    }

    func playPrevious() {
        guard !queue.isEmpty else { return }
        if currentTime > 4 {
            seek(to: 0)
            return
        }
        if let currentSong, let idx = queue.firstIndex(where: { $0.id == currentSong.id }) {
            let prevIdx = (idx - 1 + queue.count) % queue.count
            startPlayback(song: queue[prevIdx])
        } else if let first = queue.first {
            startPlayback(song: first)
        }
    }

    func addToQueue(_ song: SongItem) {
        if !queue.contains(where: { $0.id == song.id }) {
            queue.append(song)
        }
        AppSettingsStore.shared.showToast("已加入播放队列")
    }

    func removeFromQueue(_ song: SongItem) {
        queue.removeAll { $0.id == song.id }
    }

    // MARK: - 收藏与历史

    func isFavorite(_ song: SongItem) -> Bool {
        favorites.contains { $0.id == song.id }
    }

    func toggleFavorite(_ song: SongItem) {
        MolanPalette.hapticLight()
        if let idx = favorites.firstIndex(where: { $0.id == song.id }) {
            favorites.remove(at: idx)
            AppSettingsStore.shared.showToast("已取消收藏")
        } else {
            favorites.insert(song, at: 0)
            AppSettingsStore.shared.showToast("已收藏到曲库")
        }
        saveArray(favorites, to: favoritesFile)
    }

    func clearRecents() {
        recents.removeAll()
        saveArray(recents, to: recentsFile)
    }

    // MARK: - 播放核心流水线（三级缓存秒开）

    private func startPlayback(song: SongItem) {
        playTask?.cancel()
        stopCurrentPlayerObservers()

        currentSong = song
        currentResolved = nil
        isLoading = true
        isPlaying = false
        currentTime = 0
        duration = song.duration
        lyrics = []
        currentLyricIndex = 0
        recordRecent(song)
        updateNowPlayingInfo()

        // 并发拉取歌词（内置盘缓存）
        Task { [weak self] in
            let loaded = await MusicSearchService.shared.fetchLyrics(for: song)
            guard let self, self.currentSong?.id == song.id else { return }
            self.lyrics = loaded
        }

        playTask = Task { [weak self] in
            guard let self else { return }
            let settings = AppSettingsStore.shared
            let quality = settings.playQuality

            // 1. 优先命中永久离线曲库
            if let offline = DownloadStore.shared.downloadedTrack(for: song) {
                let resolved = ResolvedAudio(
                    url: offline.localURL.absoluteString,
                    backendName: "离线曲库",
                    requestedQuality: quality,
                    actualQuality: offline.quality,
                    latencyMs: 0,
                    fromCache: true,
                    fromCustomScript: false
                )
                self.beginAVPlayer(url: offline.localURL, resolved: resolved, song: song)
                return
            }

            // 2. 命中本地音频盘缓存（0 延迟秒播，零网络流量）
            if let cachedFile = MediaCacheManager.shared.cachedAudioURL(for: song, preferredQuality: quality) {
                let resolved = ResolvedAudio(
                    url: cachedFile.absoluteString,
                    backendName: "本地缓存秒播",
                    requestedQuality: quality,
                    actualQuality: quality,
                    latencyMs: 0,
                    fromCache: true,
                    fromCustomScript: false
                )
                self.beginAVPlayer(url: cachedFile, resolved: resolved, song: song)
                return
            }

            // 3. 走净化版墨澜 / 自定义脚本解析网络直链
            do {
                let resolved = try await MolanAudioResolver.shared.resolve(
                    song: song,
                    quality: quality,
                    autoFallback: settings.autoQualityFallback,
                    customScripts: settings.customScripts,
                    customPriority: settings.customPriority
                )
                guard !Task.isCancelled, self.currentSong?.id == song.id else { return }
                guard let url = URL(string: resolved.url) else {
                    throw ResolverError.invalidResponse("音频地址无效")
                }

                self.beginAVPlayer(url: url, resolved: resolved, song: song)

                // 边播边静默写入 LRU 音频盘缓存（含 QMCv2 自动解密存明文），下次重播零延迟零流量
                MediaCacheManager.shared.cacheAudioInBackground(
                    from: resolved.url,
                    headers: resolved.headers,
                    song: song,
                    quality: resolved.actualQuality,
                    ekey: resolved.ekey
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.isPlaying = false
                MolanPalette.hapticWarning()
                settings.showToast("播放失败：\(error.localizedDescription)")
            }
        }
    }

    private func beginAVPlayer(url: URL, resolved: ResolvedAudio, song: SongItem) {
        currentResolved = resolved
        configureAudioSession()
        PlaybackLogStore.shared.log("[Player] 起播 \(song.title) (\(song.platform.shortLabel)) | \(resolved.backendName) | \(resolved.actualQuality.shortBadge) | \(url.isFileURL ? "LOCAL" : (url.host ?? "REMOTE"))")

        let item: AVPlayerItem
        if url.isFileURL {
            streamProxy?.invalidate()
            streamProxy = nil
            item = AVPlayerItem(url: url)
        } else {
            streamProxy?.invalidate()
            var headers = resolved.headers
            if headers["User-Agent"] == nil {
                headers["User-Agent"] = "AppleCoreMedia/1.0.0.21A329 (iPhone; U; CPU OS 17_0 like Mac OS X)"
            }
            let proxy = AudioStreamProxy(headers: headers, ekey: resolved.ekey)
            self.streamProxy = proxy
            let asset = proxy.makeAsset(for: url)
            item = AVPlayerItem(asset: asset)
        }

        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.automaticallyWaitsToMinimizeStalling = false
        item.preferredForwardBufferDuration = 4
        self.player = newPlayer

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isLoading = false
                    let dur = observed.duration.seconds
                    if dur.isFinite && dur > 0 {
                        self.duration = dur
                    }
                    PlaybackLogStore.shared.log("[Player] 就绪开播 duration=\(Int(self.duration))s")
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    let nsErr = observed.error as NSError?
                    let errMsg = nsErr.map { "\($0.domain)(\($0.code)): \($0.localizedDescription)" } ?? "未知播放错误"
                    PlaybackLogStore.shared.log("[Player] 播放失败 -> \(errMsg)")
                    AppSettingsStore.shared.showToast("播放异常：\(observed.error?.localizedDescription ?? "音频流加载失败")")
                default:
                    break
                }
            }
        }

        timeControlObservation = newPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player === observed else { return }
                switch observed.timeControlStatus {
                case .paused:
                    if self.isPlaying {
                        self.isPlaying = false
                        self.updateNowPlayingInfo()
                    }
                case .playing:
                    self.isLoading = false
                    if !self.isPlaying {
                        self.isPlaying = true
                        self.updateNowPlayingInfo()
                    }
                case .waitingToPlayAtSpecifiedRate:
                    break
                @unknown default:
                    break
                }
            }
        }

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.35, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                    self.syncLyricIndex(for: sec)
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playNext(userInitiated: false)
            }
        }

        newPlayer.play()
        isPlaying = true
        isLoading = !url.isFileURL
        updateNowPlayingInfo()
    }

    private func stopCurrentPlayerObservers() {
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player?.pause()
        streamProxy?.invalidate()
        streamProxy = nil
    }

    private func syncLyricIndex(for time: TimeInterval) {
        guard !lyrics.isEmpty else { return }
        if let idx = lyrics.lastIndex(where: { $0.time <= time + 0.15 }) {
            if idx != currentLyricIndex {
                currentLyricIndex = idx
            }
        }
    }

    // MARK: - 后台音频 & 锁屏控制中心

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    /// 监听系统音频焦点中断（来电 / 微信语音 / 短视频抢占音频）与输出设备切换（拔耳机 / 蓝牙断开）
    private func configureAudioSessionObservers() {
        let nc = NotificationCenter.default

        nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self,
                      let info = note.userInfo,
                      let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

                switch type {
                case .began:
                    // 音频被其他 App 或来电占用 -> 立刻同步暂停并更新按钮/锁屏状态
                    self.wasPlayingBeforeInterruption = self.isPlaying || (self.player?.timeControlStatus != .paused)
                    self.player?.pause()
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                    PlaybackLogStore.shared.log("[AudioSession] 音频被占用，已自动暂停")

                case .ended:
                    let rawOpts = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                    let opts = AVAudioSession.InterruptionOptions(rawValue: rawOpts)
                    if opts.contains(.shouldResume) && self.wasPlayingBeforeInterruption {
                        self.configureAudioSession()
                        self.player?.play()
                        self.isPlaying = true
                        self.updateNowPlayingInfo()
                        PlaybackLogStore.shared.log("[AudioSession] 中断结束，已自动恢复播放")
                    }
                    self.wasPlayingBeforeInterruption = false

                @unknown default:
                    break
                }
            }
        }

        nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self,
                      let info = note.userInfo,
                      let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
                if reason == .oldDeviceUnavailable {
                    // 耳机拔出 / 蓝牙断开 -> 自动暂停（与 Apple Music 一致）
                    self.player?.pause()
                    self.isPlaying = false
                    self.wasPlayingBeforeInterruption = false
                    self.updateNowPlayingInfo()
                    PlaybackLogStore.shared.log("[AudioSession] 音频设备断开，已自动暂停")
                }
            }
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == false { self?.togglePlayPause() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true { self?.togglePlayPause() }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext(userInitiated: true) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let pos = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: pos.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let song = currentSong else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPMediaItemPropertyPlaybackDuration: max(duration, song.duration),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        if let cover = song.coverURL, !cover.isEmpty {
            Task { [weak self] in
                guard let image = await MediaCacheManager.shared.loadArtwork(urlString: cover),
                      self?.currentSong?.id == song.id else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }

    // MARK: - 持久化

    private func recordRecent(_ song: SongItem) {
        recents.removeAll { $0.id == song.id }
        recents.insert(song, at: 0)
        if recents.count > 60 {
            recents.removeLast(recents.count - 60)
        }
        saveArray(recents, to: recentsFile)
    }

    private func loadLibraryState() {
        if let d1 = try? Data(contentsOf: favoritesFile),
           let fav = try? JSONDecoder().decode([SongItem].self, from: d1) {
            favorites = fav
        }
        if let d2 = try? Data(contentsOf: recentsFile),
           let rec = try? JSONDecoder().decode([SongItem].self, from: d2) {
            recents = rec
        }
    }

    private func saveArray(_ list: [SongItem], to url: URL) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
