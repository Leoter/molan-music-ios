import Foundation
import SwiftUI
import UIKit

/// 最高缓存上限预设档位（交互直观、一键切换）
enum CacheLimitOption: Int64, CaseIterable, Identifiable, Codable {
    case mb256 = 268_435_456       // 256 MB
    case mb512 = 536_870_912       // 512 MB
    case gb1   = 1_073_741_824     // 1 GB (默认)
    case gb2   = 2_147_483_648     // 2 GB
    case gb5   = 5_368_709_120     // 5 GB
    case gb10  = 10_737_418_240    // 10 GB
    case unlimited = 0             // 无上限

    var id: Int64 { rawValue }

    var label: String {
        switch self {
        case .mb256: return "256 MB"
        case .mb512: return "512 MB"
        case .gb1: return "1 GB"
        case .gb2: return "2 GB"
        case .gb5: return "5 GB"
        case .gb10: return "10 GB"
        case .unlimited: return "无上限"
        }
    }
}

/// 缓存空间快照（用于设置页一目了然展示）
struct CacheUsageSnapshot: Equatable {
    var audioBytes: Int64 = 0
    var audioCount: Int = 0
    var artworkBytes: Int64 = 0
    var lyricBytes: Int64 = 0
    var urlCacheCount: Int = 0

    var totalBytes: Int64 {
        audioBytes + artworkBytes + lyricBytes
    }

    func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var formattedTotal: String { formatted(totalBytes) }
    var formattedAudio: String { formatted(audioBytes) }
    var formattedMeta: String { formatted(artworkBytes + lyricBytes) }
}

private struct AudioCacheRecord: Codable {
    let key: String
    let fileName: String
    var size: Int64
    var lastAccessAt: Date
}

/// 高性能三级媒体缓存管理器（音频流盘缓存 + 封面内存/盘缓存 + 歌词盘缓存）
/// - 采用严格 LRU（最近最少使用）自动淘汰机制，严格遵守用户设定的最高缓存上限
/// - 与用户手动「离线下载」的永久文件完全隔离，清理缓存绝不误删已下载歌曲
final class MediaCacheManager: ObservableObject {
    static let shared = MediaCacheManager()

    @Published private(set) var usage = CacheUsageSnapshot()
    @Published var maxCacheLimit: CacheLimitOption {
        didSet {
            UserDefaults.standard.set(maxCacheLimit.rawValue, forKey: Self.limitDefaultsKey)
            trimIfNeededAsync()
        }
    }
    @Published var autoCacheWhilePlaying: Bool {
        didSet {
            UserDefaults.standard.set(autoCacheWhilePlaying, forKey: Self.autoCacheDefaultsKey)
        }
    }

    private static let limitDefaultsKey = "molan.cache.maxLimitBytes"
    private static let autoCacheDefaultsKey = "molan.cache.autoCacheWhilePlaying"

    private let ioQueue = DispatchQueue(label: "com.leoter.molan.mediacache", qos: .utility)
    private let memoryImages = NSCache<NSString, UIImage>()
    private var inFlightAudioCache: Set<String> = []
    private var audioIndex: [String: AudioCacheRecord] = [:]

    private let rootDir: URL
    private let audioDir: URL
    private let artworkDir: URL
    private let lyricDir: URL
    private let indexFile: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.rootDir = caches.appendingPathComponent("MolanCache", isDirectory: true)
        self.audioDir = rootDir.appendingPathComponent("Audio", isDirectory: true)
        self.artworkDir = rootDir.appendingPathComponent("Artwork", isDirectory: true)
        self.lyricDir = rootDir.appendingPathComponent("Lyrics", isDirectory: true)
        self.indexFile = rootDir.appendingPathComponent("audio_index.json")

        let savedLimitRaw = UserDefaults.standard.object(forKey: Self.limitDefaultsKey) as? Int64
        self.maxCacheLimit = savedLimitRaw.flatMap(CacheLimitOption.init(rawValue:)) ?? .gb1

        if UserDefaults.standard.object(forKey: Self.autoCacheDefaultsKey) == nil {
            self.autoCacheWhilePlaying = true
        } else {
            self.autoCacheWhilePlaying = UserDefaults.standard.bool(forKey: Self.autoCacheDefaultsKey)
        }

        memoryImages.countLimit = 160
        memoryImages.totalCostLimit = 48 * 1024 * 1024 // 48 MB 内存封面缓存

        ioQueue.async { [weak self] in
            self?.prepareDirectoriesAndLoadIndex()
            self?.recalculateUsageOnIO()
        }
    }

    // MARK: - 1. 音频盘缓存（秒播零重复流量）

    static func audioKey(song: SongItem, quality: AudioQuality) -> String {
        "\(song.platform.rawValue)-\(song.songId)-\(quality.rawValue)"
    }

    /// 查找本地是否已有该首歌的音频缓存（命中即刻更新 LRU 时间并返回 file:// URL）
    func cachedAudioURL(for song: SongItem, preferredQuality: AudioQuality) -> URL? {
        ioQueue.sync {
            let exactKey = Self.audioKey(song: song, quality: preferredQuality)
            if let url = lookupAudioRecordLocked(key: exactKey) {
                return url
            }
            // 若首选档位未命中，尝试查找同一首歌已缓存的最高音质版本（实现真正秒播）
            let prefix = "\(song.platform.rawValue)-\(song.songId)-"
            let candidates = audioIndex.values
                .filter { $0.key.hasPrefix(prefix) }
                .sorted { $0.size > $1.size }
            for rec in candidates {
                if let url = lookupAudioRecordLocked(key: rec.key) {
                    return url
                }
            }
            return nil
        }
    }

    /// 播放时后台静默缓存音频流（若含 QMCv2 ekey 则自动解密保存为明文 .flac，下次零延迟秒播）
    func cacheAudioInBackground(from remoteURLString: String, headers: [String: String], song: SongItem, quality: AudioQuality, ekey: String? = nil) {
        guard autoCacheWhilePlaying else { return }
        guard let remoteURL = URL(string: remoteURLString), remoteURL.scheme?.hasPrefix("http") == true else { return }
        let key = Self.audioKey(song: song, quality: quality)

        let shouldStart: Bool = ioQueue.sync {
            if lookupAudioRecordLocked(key: key) != nil { return false }
            if inFlightAudioCache.contains(key) { return false }
            inFlightAudioCache.insert(key)
            return true
        }
        guard shouldStart else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.ioQueue.async { self.inFlightAudioCache.remove(key) }
            }

            var req = URLRequest(url: remoteURL, timeoutInterval: 90)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }

            do {
                let (tempURL, resp) = try await URLSession.shared.download(for: req)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    try? FileManager.default.removeItem(at: tempURL)
                    return
                }
                let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
                let size = (attrs?[.size] as? Int64) ?? 0
                guard size >= 32 * 1024 else {
                    try? FileManager.default.removeItem(at: tempURL)
                    return
                }

                // 若为 QMCv2 加密流，流式原地解密为标准明文 FLAC
                var finalTemp = tempURL
                var ext = Self.detectExtension(url: remoteURL, response: http, fallback: quality.defaultFileExtension)
                if let ekey, !ekey.isEmpty, let decryptor = QMCv2Decryptor(ekey: ekey) {
                    let decURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).flac")
                    FileManager.default.createFile(atPath: decURL.path, contents: nil)
                    let reader = try FileHandle(forReadingFrom: tempURL)
                    let writer = try FileHandle(forWritingTo: decURL)
                    defer {
                        try? reader.close()
                        try? writer.close()
                    }
                    var offset: Int64 = 0
                    while true {
                        let chunk = reader.readData(ofLength: 65536)
                        if chunk.isEmpty { break }
                        let plain = decryptor.decrypt(chunk, atOffset: offset)
                        writer.write(plain)
                        offset += Int64(chunk.count)
                    }
                    try? FileManager.default.removeItem(at: tempURL)
                    finalTemp = decURL
                    ext = "flac"
                }

                let safeName = "\(Self.stableHash(key)).\(ext)"

                self.ioQueue.async {
                    let dest = self.audioDir.appendingPathComponent(safeName)
                    try? FileManager.default.removeItem(at: dest)
                    do {
                        try FileManager.default.moveItem(at: finalTemp, to: dest)
                        self.audioIndex[key] = AudioCacheRecord(
                            key: key,
                            fileName: safeName,
                            size: size,
                            lastAccessAt: Date()
                        )
                        self.saveIndexLocked()
                        self.trimLocked(limitBytes: self.maxCacheLimit.rawValue)
                        self.recalculateUsageOnIO()
                    } catch {
                        try? FileManager.default.removeItem(at: finalTemp)
                    }
                }
            } catch {
                // 静默忽略后台缓存失败
            }
        }
    }

    // MARK: - 2. 封面图片二级缓存（内存 NSCache + 磁盘）

    func loadArtwork(urlString: String) async -> UIImage? {
        guard let url = URL(string: urlString), !urlString.isEmpty else { return nil }
        let cacheKey = Self.stableHash(urlString) as NSString

        if let mem = memoryImages.object(forKey: cacheKey) {
            return mem
        }

        let diskURL = artworkDir.appendingPathComponent("\(cacheKey).img")
        if let diskData = ioQueue.sync(execute: { try? Data(contentsOf: diskURL) }),
           let image = UIImage(data: diskData) {
            memoryImages.setObject(image, forKey: cacheKey, cost: diskData.count)
            ioQueue.async {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: diskURL.path)
            }
            return image
        }

        do {
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let image = UIImage(data: data) else {
                return nil
            }
            memoryImages.setObject(image, forKey: cacheKey, cost: data.count)
            ioQueue.async { [weak self] in
                guard let self else { return }
                try? data.write(to: diskURL, options: .atomic)
                self.trimLocked(limitBytes: self.maxCacheLimit.rawValue)
                self.recalculateUsageOnIO()
            }
            return image
        } catch {
            return nil
        }
    }

    // MARK: - 3. 歌词盘缓存

    func cachedLyrics(for song: SongItem) -> String? {
        let file = lyricDir.appendingPathComponent("\(Self.stableHash(song.id)).lrc")
        return ioQueue.sync {
            try? String(contentsOf: file, encoding: .utf8)
        }
    }

    func saveLyrics(_ rawPayload: String, for song: SongItem) {
        let file = lyricDir.appendingPathComponent("\(Self.stableHash(song.id)).lrc")
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? rawPayload.write(to: file, atomically: true, encoding: .utf8)
            self.recalculateUsageOnIO()
        }
    }

    // MARK: - 4. 统计与手动清理（交互极简）

    func refreshUsage(urlCacheCount: Int? = nil) {
        ioQueue.async { [weak self] in
            self?.recalculateUsageOnIO(overrideURLCount: urlCacheCount)
        }
    }

    func clearAudioCache() async -> Int64 {
        await withCheckedContinuation { cont in
            ioQueue.async { [weak self] in
                guard let self else { cont.resume(returning: 0); return }
                let freed = self.directorySizeLocked(self.audioDir)
                self.wipeDirectoryLocked(self.audioDir)
                self.audioIndex.removeAll()
                self.saveIndexLocked()
                self.recalculateUsageOnIO()
                cont.resume(returning: freed)
            }
        }
    }

    func clearArtworkAndLyricsCache() async -> Int64 {
        memoryImages.removeAllObjects()
        return await withCheckedContinuation { cont in
            ioQueue.async { [weak self] in
                guard let self else { cont.resume(returning: 0); return }
                let freed = self.directorySizeLocked(self.artworkDir) + self.directorySizeLocked(self.lyricDir)
                self.wipeDirectoryLocked(self.artworkDir)
                self.wipeDirectoryLocked(self.lyricDir)
                self.recalculateUsageOnIO()
                cont.resume(returning: freed)
            }
        }
    }

    func clearAllCaches(alsoClearURLCache: (() async -> Void)? = nil) async -> Int64 {
        let freedAudio = await clearAudioCache()
        let freedMeta = await clearArtworkAndLyricsCache()
        URLCache.shared.removeAllCachedResponses()
        if let alsoClearURLCache {
            await alsoClearURLCache()
        }
        refreshUsage(urlCacheCount: 0)
        return freedAudio + freedMeta
    }

    // MARK: - 内部 LRU 管理

    private func trimIfNeededAsync() {
        let limit = maxCacheLimit.rawValue
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.trimLocked(limitBytes: limit)
            self.recalculateUsageOnIO()
        }
    }

    private func prepareDirectoriesAndLoadIndex() {
        let fm = FileManager.default
        for dir in [rootDir, audioDir, artworkDir, lyricDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if let data = try? Data(contentsOf: indexFile),
           let decoded = try? JSONDecoder().decode([String: AudioCacheRecord].self, from: data) {
            // 仅保留磁盘上真实存在的条目
            var valid: [String: AudioCacheRecord] = [:]
            for (k, rec) in decoded {
                let path = audioDir.appendingPathComponent(rec.fileName).path
                if fm.fileExists(atPath: path) {
                    valid[k] = rec
                }
            }
            audioIndex = valid
        }
    }

    private func lookupAudioRecordLocked(key: String) -> URL? {
        guard var rec = audioIndex[key] else { return nil }
        let fileURL = audioDir.appendingPathComponent(rec.fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            audioIndex.removeValue(forKey: key)
            saveIndexLocked()
            return nil
        }
        rec.lastAccessAt = Date()
        audioIndex[key] = rec
        saveIndexLocked()
        return fileURL
    }

    /// 严格按 LRU 顺序清理超出上限的音频和封面缓存
    private func trimLocked(limitBytes: Int64) {
        guard limitBytes > 0 else { return }
        var audioBytes = directorySizeLocked(audioDir)
        var artworkBytes = directorySizeLocked(artworkDir)
        let lyricBytes = directorySizeLocked(lyricDir)
        var total = audioBytes + artworkBytes + lyricBytes
        guard total > limitBytes else { return }

        // 先按最久未播放淘汰音频盘缓存（体积大、回收效率最高）
        let sortedAudio = audioIndex.values.sorted { $0.lastAccessAt < $1.lastAccessAt }
        for rec in sortedAudio {
            guard total > limitBytes else { break }
            let url = audioDir.appendingPathComponent(rec.fileName)
            try? FileManager.default.removeItem(at: url)
            audioIndex.removeValue(forKey: rec.key)
            audioBytes = max(0, audioBytes - rec.size)
            total = max(0, total - rec.size)
        }
        saveIndexLocked()

        // 若仍超出上限，再按修改时间淘汰旧封面图
        if total > limitBytes {
            let fm = FileManager.default
            let files = (try? fm.contentsOfDirectory(
                at: artworkDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            )) ?? []
            let sortedArt = files.sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
            for file in sortedArt {
                guard total > limitBytes else { break }
                let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try? fm.removeItem(at: file)
                artworkBytes = max(0, artworkBytes - size)
                total = max(0, total - size)
            }
        }
    }

    private func recalculateUsageOnIO(overrideURLCount: Int? = nil) {
        let aBytes = directorySizeLocked(audioDir)
        let aCount = audioIndex.count
        let artBytes = directorySizeLocked(artworkDir)
        let lyrBytes = directorySizeLocked(lyricDir)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let urlCount = overrideURLCount ?? self.usage.urlCacheCount
            self.usage = CacheUsageSnapshot(
                audioBytes: aBytes,
                audioCount: aCount,
                artworkBytes: artBytes,
                lyricBytes: lyrBytes,
                urlCacheCount: urlCount
            )
        }
    }

    private func saveIndexLocked() {
        if let data = try? JSONEncoder().encode(audioIndex) {
            try? data.write(to: indexFile, options: .atomic)
        }
    }

    private func directorySizeLocked(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return urls.reduce(0) { sum, url in
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return sum + size
        }
    }

    private func wipeDirectoryLocked(_ dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in urls {
            try? fm.removeItem(at: url)
        }
    }

    private static func stableHash(_ text: String) -> String {
        var h: UInt64 = 14695981039346656037
        for b in text.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return String(format: "%016llx", h)
    }

    static func detectExtension(url: URL, response: HTTPURLResponse, fallback: String) -> String {
        let pathExt = url.pathExtension.lowercased()
        if ["flac", "mp3", "m4a", "wav", "aac", "ogg"].contains(pathExt) {
            return pathExt
        }
        let mime = (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if mime.contains("flac") { return "flac" }
        if mime.contains("wav") { return "wav" }
        if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
        if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
        return fallback
    }
}

/// 带二级缓存的家族风封面图组件（滑动丝滑、离线可见、纳入统一缓存上限管理）
struct CachedArtworkView: View {
    let urlString: String?
    var size: CGFloat = 52
    var cornerRadius: CGFloat = 14

    @State private var uiImage: UIImage?

    var body: some View {
        Group {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    MolanPalette.mint
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.36, weight: .semibold))
                        .foregroundStyle(MolanPalette.green)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(MolanPalette.border, lineWidth: 0.8)
        )
        .task(id: urlString) {
            guard let urlString, !urlString.isEmpty else {
                uiImage = nil
                return
            }
            uiImage = await MediaCacheManager.shared.loadArtwork(urlString: urlString)
        }
    }
}
