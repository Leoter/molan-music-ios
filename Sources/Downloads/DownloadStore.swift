import Foundation

/// 永久离线音频下载管理器
/// - 文件保存在 `Documents/Downloads/`，可在系统「文件」App 直接查看或导出
/// - 若目标歌曲已在盘缓存中且匹配音质，毫秒级零流量复用，绝不重复下载
@MainActor
final class DownloadStore: ObservableObject {
    static let shared = DownloadStore()

    @Published private(set) var tracks: [DownloadedTrack] = []
    @Published private(set) var activeTasks: [ActiveDownloadTask] = []

    private let indexFile: URL

    var totalDownloadedBytes: Int64 {
        tracks.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: totalDownloadedBytes, countStyle: .file)
    }

    private init() {
        self.indexFile = DownloadPaths.appSupportDirectory.appendingPathComponent("downloads.json")
        load()
    }

    func downloadedTrack(for song: SongItem) -> DownloadedTrack? {
        tracks.first { $0.song.id == song.id && FileManager.default.fileExists(atPath: $0.localURL.path) }
    }

    func isDownloaded(_ song: SongItem) -> Bool {
        downloadedTrack(for: song) != nil
    }

    func isDownloading(_ song: SongItem) -> Bool {
        activeTasks.contains { $0.id == song.id }
    }

    /// 一键下载歌曲到本地永久曲库
    func download(song: SongItem, quality: AudioQuality? = nil) {
        let settings = AppSettingsStore.shared
        let targetQuality = quality ?? settings.downloadQuality

        if isDownloading(song) {
            settings.showToast("正在下载中，请稍候")
            return
        }

        activeTasks.insert(
            ActiveDownloadTask(id: song.id, song: song, quality: targetQuality, progress: 0.05, statusText: "解析音频中…"),
            at: 0
        )

        Task {
            await performDownload(song: song, quality: targetQuality)
        }
    }

    func deleteTrack(_ track: DownloadedTrack) {
        try? FileManager.default.removeItem(at: track.localURL)
        tracks.removeAll { $0.id == track.id }
        save()
    }

    func deleteAllTracks() -> Int64 {
        let freed = totalDownloadedBytes
        for t in tracks {
            try? FileManager.default.removeItem(at: t.localURL)
        }
        tracks.removeAll()
        save()
        return freed
    }

    // MARK: - 下载执行流水线

    private func performDownload(song: SongItem, quality: AudioQuality) async {
        let settings = AppSettingsStore.shared
        defer {
            activeTasks.removeAll { $0.id == song.id }
        }

        // 1. 优先检查盘缓存（若已有高音质缓存，直接零流量转存）
        if let cachedURL = MediaCacheManager.shared.cachedAudioURL(for: song, preferredQuality: quality),
           FileManager.default.fileExists(atPath: cachedURL.path) {
            updateTask(id: song.id, progress: 0.85, status: "命中本地缓存，秒速保存…")
            let ext = cachedURL.pathExtension.isEmpty ? quality.defaultFileExtension : cachedURL.pathExtension
            if let saved = copyToPermanentDownloads(from: cachedURL, song: song, quality: quality, ext: ext, backendName: "本地缓存复用") {
                upsertTrack(saved)
                MolanPalette.hapticSuccess()
                settings.showToast("已秒速保存到曲库：\(song.title)")
                return
            }
        }

        // 2. 走净化版墨澜/自定义脚本解析音频直链
        updateTask(id: song.id, progress: 0.15, status: "解析直链中…")
        let resolved: ResolvedAudio
        do {
            resolved = try await MolanAudioResolver.shared.resolve(
                song: song,
                quality: quality,
                autoFallback: settings.autoQualityFallback,
                customScripts: settings.customScripts,
                customPriority: settings.customPriority
            )
        } catch {
            MolanPalette.hapticWarning()
            settings.showToast("下载失败：\(error.localizedDescription)")
            return
        }

        guard let remoteURL = URL(string: resolved.url) else {
            settings.showToast("下载失败：无效音频地址")
            return
        }

        updateTask(id: song.id, progress: 0.30, status: "下载中（\(resolved.actualQuality.shortBadge)）…")
        do {
            var req = URLRequest(url: remoteURL, timeoutInterval: 90)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            for (k, v) in resolved.headers {
                req.setValue(v, forHTTPHeaderField: k)
            }

            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw ResolverError.invalidResponse("服务器返回异常状态")
            }

            let expected = resp.expectedContentLength
            let decryptor = resolved.ekey.flatMap { QMCv2Decryptor(ekey: $0) }
            let ext = decryptor != nil
                ? "flac"
                : MediaCacheManager.detectExtension(url: remoteURL, response: http, fallback: resolved.actualQuality.defaultFileExtension)
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmpURL)
            defer {
                try? handle.close()
                try? FileManager.default.removeItem(at: tmpURL)
            }

            var buffer = Data()
            buffer.reserveCapacity(65536)
            var received: Int64 = 0
            var lastReport = Date()

            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 65536 {
                    let outChunk = decryptor?.decrypt(buffer, atOffset: received) ?? buffer
                    try handle.write(contentsOf: outChunk)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if Date().timeIntervalSince(lastReport) >= 0.15 {
                        lastReport = Date()
                        let ratio = expected > 0 ? min(0.95, 0.30 + 0.65 * Double(received) / Double(expected)) : 0.65
                        let sizeStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                        updateTask(id: song.id, progress: ratio, status: decryptor == nil ? "已接收 \(sizeStr)…" : "边下边解密 \(sizeStr)…")
                    }
                }
            }
            if !buffer.isEmpty {
                let outChunk = decryptor?.decrypt(buffer, atOffset: received) ?? buffer
                try handle.write(contentsOf: outChunk)
                received += Int64(buffer.count)
            }
            try handle.close()

            guard received >= 24 * 1024 else {
                throw ResolverError.invalidResponse("音频文件过小，可能已失效")
            }

            if let saved = copyToPermanentDownloads(
                from: tmpURL,
                song: song,
                quality: resolved.actualQuality,
                ext: ext,
                backendName: resolved.backendName
            ) {
                upsertTrack(saved)
                MolanPalette.hapticSuccess()
                settings.showToast("下载完成：\(song.title) (\(resolved.actualQuality.shortBadge))")
            }
        } catch {
            MolanPalette.hapticWarning()
            settings.showToast("下载失败：\(error.localizedDescription)")
        }
    }

    private func copyToPermanentDownloads(
        from sourceURL: URL,
        song: SongItem,
        quality: AudioQuality,
        ext: String,
        backendName: String
    ) -> DownloadedTrack? {
        let fileName = "\(song.safeFileStem) [\(quality.shortBadge)].\(ext)"
        let destURL = DownloadPaths.downloadsDirectory.appendingPathComponent(fileName)
        let fm = FileManager.default
        try? fm.removeItem(at: destURL)
        do {
            try fm.copyItem(at: sourceURL, to: destURL)
            let attrs = try fm.attributesOfItem(atPath: destURL.path)
            let size = (attrs[.size] as? Int64) ?? 0
            return DownloadedTrack(
                id: song.id,
                song: song,
                quality: quality,
                backendName: backendName,
                fileName: fileName,
                fileSize: size,
                downloadedAt: Date()
            )
        } catch {
            return nil
        }
    }

    private func updateTask(id: String, progress: Double, status: String) {
        if let idx = activeTasks.firstIndex(where: { $0.id == id }) {
            activeTasks[idx].progress = progress
            activeTasks[idx].statusText = status
        }
    }

    private func upsertTrack(_ track: DownloadedTrack) {
        tracks.removeAll { $0.id == track.id }
        tracks.insert(track, at: 0)
        save()
    }

    private func load() {
        if let data = try? Data(contentsOf: indexFile),
           let list = try? JSONDecoder().decode([DownloadedTrack].self, from: data) {
            tracks = list.filter { FileManager.default.fileExists(atPath: $0.localURL.path) }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(tracks) {
            try? data.write(to: indexFile, options: .atomic)
        }
    }
}
