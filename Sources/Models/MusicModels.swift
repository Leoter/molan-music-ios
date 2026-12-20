import Foundation

/// 外观模式（默认浅色暖纸白，支持深松柏暗色与跟随系统）
enum AppearanceMode: String, CaseIterable, Identifiable, Codable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 支持的音乐平台（对应墨澜 v2.4.0 source 键）
enum MusicPlatform: String, CaseIterable, Identifiable, Codable, Hashable {
    case tx
    case wy
    case kw
    case kg
    case mg
    case qs
    case joox

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tx: return "QQ音乐"
        case .wy: return "网易云"
        case .kw: return "酷我"
        case .kg: return "酷狗"
        case .mg: return "咪咕"
        case .qs: return "汽水"
        case .joox: return "JOOX"
        }
    }

    var shortLabel: String {
        switch self {
        case .tx: return "QQ"
        case .wy: return "网易"
        case .kw: return "酷我"
        case .kg: return "酷狗"
        case .mg: return "咪咕"
        case .qs: return "汽水"
        case .joox: return "JOOX"
        }
    }

    /// 原生搜索支持的五大主流平台
    static var searchablePlatforms: [MusicPlatform] {
        [.tx, .wy, .kw, .kg, .mg]
    }
}

/// 音质档位（完整兼容墨澜 v2.4.0 8 档音质）
enum AudioQuality: String, CaseIterable, Identifiable, Codable, Hashable {
    case k128 = "128k"
    case k320 = "320k"
    case flac = "flac"
    case flac24bit = "flac24bit"
    case hires = "hires"
    case atmos = "atmos"
    case atmosPlus = "atmos_plus"
    case master = "master"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .k128: return "标准 128k"
        case .k320: return "高品 320k"
        case .flac: return "无损 FLAC"
        case .flac24bit: return "24bit 无损"
        case .hires: return "Hi-Res"
        case .atmos: return "全景声"
        case .atmosPlus: return "臻品全景声"
        case .master: return "臻品母带"
        }
    }

    var shortBadge: String {
        switch self {
        case .k128: return "128K"
        case .k320: return "320K"
        case .flac: return "FLAC"
        case .flac24bit: return "24BIT"
        case .hires: return "HR"
        case .atmos: return "ATMOS"
        case .atmosPlus: return "ATMOS+"
        case .master: return "母带"
        }
    }

    /// 常见用户选择档位
    static var pickerChoices: [AudioQuality] {
        [.k128, .k320, .flac, .hires, .atmos, .master]
    }

    /// 当首选音质全后端不可用时的自动降级链
    var fallbackChain: [AudioQuality] {
        switch self {
        case .master: return [.master, .hires, .flac, .k320, .k128]
        case .atmosPlus: return [.atmosPlus, .atmos, .flac, .k320, .k128]
        case .atmos: return [.atmos, .flac, .k320, .k128]
        case .hires: return [.hires, .flac, .k320, .k128]
        case .flac24bit: return [.flac24bit, .flac, .k320, .k128]
        case .flac: return [.flac, .k320, .k128]
        case .k320: return [.k320, .k128]
        case .k128: return [.k128]
        }
    }

    var defaultFileExtension: String {
        switch self {
        case .k128, .k320: return "mp3"
        case .flac, .flac24bit, .hires, .atmos, .atmosPlus, .master: return "flac"
        }
    }
}

/// 各平台真实首页推荐歌单
struct RecommendedPlaylist: Identifiable, Codable, Hashable {
    let playlistId: String
    let platform: MusicPlatform
    let title: String
    let creator: String
    let coverURL: String?
    let playCount: Int64
    let trackCount: Int
    var summary: String = ""

    var id: String { "\(platform.rawValue)-\(playlistId)" }

    var formattedPlayCount: String {
        if playCount >= 100_000_000 {
            return String(format: "%.1f亿", Double(playCount) / 100_000_000.0)
        } else if playCount >= 10_000 {
            return String(format: "%.1f万", Double(playCount) / 10_000.0)
        } else if playCount > 0 {
            return "\(playCount)"
        }
        return ""
    }
}

/// 统一歌曲实体
struct SongItem: Identifiable, Codable, Hashable {
    /// 平台内唯一 ID（QQ: songmid, 网易: songId, 酷我: rid, 酷狗: hash, 咪咕: copyrightId/songId）
    let songId: String
    let platform: MusicPlatform
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let coverURL: String?
    /// 平台附加字段（例如酷狗 albumId、QQ 媒体 mid、咪咕 contentId）
    var extraId: String?
    var albumId: String?

    var id: String { "\(platform.rawValue)-\(songId)" }

    var formattedDuration: String {
        guard duration > 0 else { return "--:--" }
        let total = Int(duration)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var safeFileStem: String {
        let raw = "\(artist) - \(title)"
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? songId : String(cleaned.prefix(80))
    }
}

/// 音频解析结果
struct ResolvedAudio: Codable, Hashable {
    let url: String
    let backendName: String
    let requestedQuality: AudioQuality
    let actualQuality: AudioQuality
    let latencyMs: Int
    let fromCache: Bool
    let fromCustomScript: Bool
    var headers: [String: String] = [:]
    /// QMCv2 加密无损流解密密钥（非空时由原生 QMCv2Decryptor 实时解密为标准 FLAC）
    var ekey: String? = nil
}

/// 解析诊断日志
struct ResolveTraceEntry: Identifiable, Codable {
    let id: UUID
    let timestamp: Date
    let platform: MusicPlatform
    let songTitle: String
    let songId: String
    let quality: AudioQuality
    let backendName: String
    let succeeded: Bool
    let latencyMs: Int
    let message: String

    init(
        platform: MusicPlatform,
        songTitle: String,
        songId: String,
        quality: AudioQuality,
        backendName: String,
        succeeded: Bool,
        latencyMs: Int,
        message: String
    ) {
        self.id = UUID()
        self.timestamp = Date()
        self.platform = platform
        self.songTitle = songTitle
        self.songId = songId
        self.quality = quality
        self.backendName = backendName
        self.succeeded = succeeded
        self.latencyMs = latencyMs
        self.message = message
    }
}

/// LRC 歌词行
struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: TimeInterval
    let text: String
    var translation: String?
}

enum LyricParser {
    private static let timeRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]"#)

    static func parse(lrc: String, translationLrc: String? = nil) -> [LyricLine] {
        let baseLines = parseSingle(lrc)
        guard let translationLrc, !translationLrc.isEmpty else { return baseLines }
        let transLines = parseSingle(translationLrc)
        guard !transLines.isEmpty else { return baseLines }

        return baseLines.map { line in
            var copy = line
            if let match = transLines.first(where: { abs($0.time - line.time) < 0.6 }) {
                copy.translation = match.text
            }
            return copy
        }
    }

    private static func parseSingle(_ raw: String) -> [LyricLine] {
        guard let regex = timeRegex else { return [] }
        var result: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let nsLine = rawLine as NSString
            let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }
            let lastRange = matches.last!.range
            let content = nsLine.substring(from: lastRange.location + lastRange.length)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            for match in matches {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                var msVal: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let frac = nsLine.substring(with: match.range(at: 3))
                    if frac.count == 2 {
                        msVal = (Double(frac) ?? 0) / 100.0
                    } else if frac.count == 3 {
                        msVal = (Double(frac) ?? 0) / 1000.0
                    } else {
                        msVal = (Double(frac) ?? 0) / 10.0
                    }
                }
                let time = (Double(minStr) ?? 0) * 60.0 + (Double(secStr) ?? 0) + msVal
                result.append(LyricLine(time: time, text: content))
            }
        }
        return result.sorted { $0.time < $1.time }
    }
}

/// 本地已下载离线音频记录
struct DownloadedTrack: Identifiable, Codable, Hashable {
    let id: String
    let song: SongItem
    let quality: AudioQuality
    let backendName: String
    let fileName: String
    let fileSize: Int64
    let downloadedAt: Date

    var localURL: URL {
        DownloadPaths.downloadsDirectory.appendingPathComponent(fileName)
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

/// 正在进行的下载任务状态
struct ActiveDownloadTask: Identifiable {
    let id: String
    let song: SongItem
    let quality: AudioQuality
    var progress: Double
    var statusText: String
    var failedMessage: String?
}

/// 自定义洛雪 JS 音源脚本配置
struct CustomLXScript: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var version: String
    var author: String
    var descriptionText: String
    var rawScript: String
    var isEnabled: Bool
    var addedAt: Date
    var sourceURL: String?

    init(
        id: UUID = UUID(),
        name: String,
        version: String = "1.0.0",
        author: String = "自定义",
        descriptionText: String = "",
        rawScript: String,
        isEnabled: Bool = true,
        addedAt: Date = Date(),
        sourceURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.descriptionText = descriptionText
        self.rawScript = rawScript
        self.isEnabled = isEnabled
        self.addedAt = addedAt
        self.sourceURL = sourceURL
    }
}

enum CustomScriptPriority: String, CaseIterable, Identifiable, Codable {
    case builtInFirst
    case customFirst

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .builtInFirst: return "内置引擎优先，失败时走自定义脚本"
        case .customFirst: return "自定义脚本优先，失败时走内置引擎"
        }
    }
}

enum RepeatMode: String, CaseIterable, Codable {
    case listLoop
    case singleLoop
    case shuffle

    var icon: String {
        switch self {
        case .listLoop: return "repeat"
        case .singleLoop: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    var label: String {
        switch self {
        case .listLoop: return "列表循环"
        case .singleLoop: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var next: RepeatMode {
        switch self {
        case .listLoop: return .singleLoop
        case .singleLoop: return .shuffle
        case .shuffle: return .listLoop
        }
    }
}

enum DownloadPaths {
    static var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("MolanMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
