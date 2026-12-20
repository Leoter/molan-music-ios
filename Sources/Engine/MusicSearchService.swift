import Foundation

/// 多平台零登录公开搜索与 LRC 歌词引擎（v1.0.1 极速净化版）
/// - QQ 音乐改用实测秒回的落月 v2 搜索 + `c.y.qq.com` 双兜底（彻底修复旧 musicu.fcg 2001 报错）
/// - 酷狗改用实测 HTTPS 正常的 `songsearch.kugou.com/song_search_v2`
/// - 统一强力解码 `\uXXXX`、`\\u0026`、`&amp;`、`&nbsp;`、`&apos;` 等转义乱码
actor MusicSearchService {
    static let shared = MusicSearchService()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 7
        cfg.timeoutIntervalForResource = 9
        return URLSession(configuration: cfg)
    }()

    /// 聚合搜索（platform 为 nil 时优先并发搜高可用平台并把 QQ/酷我放前列确保点开秒播）
    func search(keyword: String, platform: MusicPlatform?, limit: Int = 20) async -> [SongItem] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let platform {
            return await searchSinglePlatform(platform, keyword: trimmed, limit: limit)
        }

        // 并发搜索，优先让实测最稳的 QQ 与酷我结果靠前展示
        let targets: [MusicPlatform] = [.tx, .kw, .wy, .kg, .mg]
        let perPlatform = max(8, limit / 2)

        return await withTaskGroup(of: (MusicPlatform, [SongItem]).self) { group in
            for p in targets {
                group.addTask {
                    let list = await self.searchSinglePlatform(p, keyword: trimmed, limit: perPlatform)
                    return (p, list)
                }
            }
            var buckets: [MusicPlatform: [SongItem]] = [:]
            for await (p, list) in group {
                buckets[p] = list
            }
            var merged: [SongItem] = []
            var seen: Set<String> = []
            let maxRows = buckets.values.map(\.count).max() ?? 0
            for idx in 0..<maxRows {
                for p in targets {
                    guard let arr = buckets[p], idx < arr.count else { continue }
                    let song = arr[idx]
                    if seen.insert(song.id).inserted {
                        merged.append(song)
                    }
                }
            }
            return merged
        }
    }

    func searchSinglePlatform(_ platform: MusicPlatform, keyword: String, limit: Int) async -> [SongItem] {
        switch platform {
        case .tx:
            if let list = try? await searchQQViaVkeys(keyword: keyword, limit: limit), !list.isEmpty {
                return list
            }
            return (try? await searchQQViaOfficial(keyword: keyword, limit: limit)) ?? []
        case .wy: return (try? await searchNetEase(keyword: keyword, limit: limit)) ?? []
        case .kw: return (try? await searchKuwo(keyword: keyword, limit: limit)) ?? []
        case .kg: return (try? await searchKugou(keyword: keyword, limit: limit)) ?? []
        case .mg: return (try? await searchMigu(keyword: keyword, limit: limit)) ?? []
        case .qs, .joox: return []
        }
    }

    // MARK: - 1. QQ 音乐搜索（落月 v2 秒搜 + c.y.qq.com 官方备用）

    private func searchQQViaVkeys(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        var req = URLRequest(url: URL(string: "https://api.vkeys.cn/v2/music/tencent?word=\(enc)&num=\(limit)")!, timeoutInterval: 6)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item -> SongItem? in
            guard let mid = item["mid"] as? String, !mid.isEmpty,
                  let rawTitle = item["song"] as? String else { return nil }
            let title = Self.cleanText(rawTitle)
            let singer = Self.cleanText((item["singer"] as? String) ?? "未知歌手")
            let album = Self.cleanText((item["album"] as? String) ?? "")
            var cover = (item["cover"] as? String).map(Self.cleanURL)
            if let c = cover, c.hasPrefix("http://") {
                cover = c.replacingOccurrences(of: "http://", with: "https://")
            }
            let duration = Self.parseIntervalString(item["interval"] as? String)
            return SongItem(
                songId: mid,
                platform: .tx,
                title: title,
                artist: singer,
                album: album,
                duration: duration,
                coverURL: cover,
                extraId: "\(item["id"] ?? "")"
            )
        }
    }

    private func searchQQViaOfficial(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        var req = URLRequest(url: URL(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?w=\(enc)&p=1&n=\(limit)&format=json")!, timeoutInterval: 6)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let songObj = dataObj["song"] as? [String: Any],
              let list = songObj["list"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item -> SongItem? in
            guard let mid = item["songmid"] as? String, !mid.isEmpty,
                  let rawTitle = item["songname"] as? String else { return nil }
            let singers = (item["singer"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .map(Self.cleanText)
                .joined(separator: " / ") ?? "未知歌手"
            let albumName = Self.cleanText((item["albumname"] as? String) ?? "")
            let albumMid = (item["albummid"] as? String) ?? ""
            let cover = albumMid.isEmpty ? nil : "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg"
            let interval = TimeInterval((item["interval"] as? Int) ?? 0)
            return SongItem(
                songId: mid,
                platform: .tx,
                title: Self.cleanText(rawTitle),
                artist: singers,
                album: albumName,
                duration: interval,
                coverURL: cover,
                extraId: "\(item["songid"] ?? "")",
                albumId: albumMid
            )
        }
    }

    // MARK: - 2. 网易云音乐公开搜索

    private func searchNetEase(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://music.163.com/api/cloudsearch/pc?s=\(enc)&type=1&limit=\(limit)&offset=0"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else {
            return []
        }

        return songs.compactMap { item -> SongItem? in
            guard let idNum = item["id"], let rawTitle = item["name"] as? String else { return nil }
            let artists = (item["ar"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .map(Self.cleanText)
                .joined(separator: " / ") ?? "未知歌手"
            let al = item["al"] as? [String: Any]
            let albumName = Self.cleanText((al?["name"] as? String) ?? "")
            var pic = (al?["picUrl"] as? String).map(Self.cleanURL)
            if let p = pic, p.hasPrefix("http://") {
                pic = p.replacingOccurrences(of: "http://", with: "https://")
            }
            if let p = pic, !p.isEmpty {
                pic = "\(p)?param=500y500"
            }
            let dt = TimeInterval((item["dt"] as? Int) ?? 0) / 1000.0
            return SongItem(
                songId: "\(idNum)",
                platform: .wy,
                title: Self.cleanText(rawTitle),
                artist: artists,
                album: albumName,
                duration: dt,
                coverURL: pic
            )
        }
    }

    // MARK: - 3. 酷我音乐公开搜索（彻底根治单引号伪 JSON 与 \u0026 / &nbsp; 乱码）

    private func searchKuwo(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://search.kuwo.cn/r.s?all=\(enc)&ft=music&itemset=web_2013&client=kt&pn=0&rn=\(limit)&rformat=json&encoding=utf8"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 7)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        var jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if jsonObj == nil, let raw = String(data: data, encoding: .utf8) {
            let normalized = Self.normalizeKuwoSingleQuotedJSON(raw)
            if let d2 = normalized.data(using: .utf8) {
                jsonObj = try? JSONSerialization.jsonObject(with: d2) as? [String: Any]
            }
        }
        guard let root = jsonObj, let list = root["abslist"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> SongItem? in
            let rawId = (item["MUSICRID"] as? String) ?? (item["DC_TARGETID"] as? String) ?? ""
            let rid = rawId.replacingOccurrences(of: "MUSIC_", with: "")
            guard !rid.isEmpty else { return nil }
            let title = Self.cleanText((item["SONGNAME"] as? String) ?? (item["NAME"] as? String) ?? "")
            guard !title.isEmpty else { return nil }
            let artist = Self.cleanText((item["ARTIST"] as? String) ?? "未知歌手")
            let album = Self.cleanText((item["ALBUM"] as? String) ?? "")
            let duration = TimeInterval(Int("\(item["DURATION"] ?? 0)") ?? 0)
            var cover: String?
            if let picPath = item["web_albumpic_short"] as? String, !picPath.isEmpty {
                cover = "https://img4.kuwo.cn/star/albumcover/\(picPath.replacingOccurrences(of: "120/", with: "500/"))"
            }
            return SongItem(
                songId: rid,
                platform: .kw,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: cover
            )
        }
    }

    // MARK: - 4. 酷狗音乐公开搜索（使用有效 HTTPS 证书的 songsearch.kugou.com）

    private func searchKugou(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://songsearch.kugou.com/song_search_v2?keyword=\(enc)&page=1&pagesize=\(limit)&platform=WebFilter"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 6)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let lists = dataObj["lists"] as? [[String: Any]] else {
            return []
        }

        return lists.compactMap { item -> SongItem? in
            let hash = (item["SQFileHash"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? (item["HQFileHash"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? (item["FileHash"] as? String)
                ?? ""
            guard !hash.isEmpty else { return nil }
            let title = Self.cleanText((item["SongName"] as? String) ?? (item["FileName"] as? String) ?? "")
            guard !title.isEmpty else { return nil }
            let artist = Self.cleanText((item["SingerName"] as? String) ?? "未知歌手")
            let album = Self.cleanText((item["AlbumName"] as? String) ?? "")
            let albumId = "\(item["AlbumID"] ?? "")"
            let duration = TimeInterval((item["Duration"] as? Int) ?? 0)
            var cover = (item["Image"] as? String)?.replacingOccurrences(of: "{size}", with: "400")
            if let c = cover, c.hasPrefix("http://") {
                cover = c.replacingOccurrences(of: "http://", with: "https://")
            }
            return SongItem(
                songId: hash,
                platform: .kg,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: cover,
                extraId: (item["FileHash"] as? String),
                albumId: albumId
            )
        }
    }

    // MARK: - 5. 咪咕音乐公开搜索

    private func searchMigu(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://pd.musicapp.migu.cn/MIGUM3.0/v1.0/content/search_all.do?text=\(enc)&pageNo=1&pageSize=\(limit)&searchSwitch=%7B%22song%22:1%7D"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 6)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        req.setValue("014000D", forHTTPHeaderField: "channel")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resultData = root["songResultData"] as? [String: Any],
              let list = resultData["result"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item -> SongItem? in
            let songId = (item["id"] as? String) ?? (item["copyrightId"] as? String) ?? ""
            guard !songId.isEmpty, let rawTitle = item["name"] as? String else { return nil }
            let singers = (item["singers"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .map(Self.cleanText)
                .joined(separator: " / ") ?? "未知歌手"
            let albums = Self.cleanText((item["albums"] as? [[String: Any]])?.first?["name"] as? String ?? "")
            let imgs = item["imgItems"] as? [[String: Any]]
            let cover = ((imgs?.last?["img"] as? String) ?? (imgs?.first?["img"] as? String)).map(Self.cleanURL)
            let lyricUrl = (item["lyricUrl"] as? String).map(Self.cleanURL)
            return SongItem(
                songId: songId,
                platform: .mg,
                title: Self.cleanText(rawTitle),
                artist: singers,
                album: albums,
                duration: 0,
                coverURL: cover,
                extraId: lyricUrl
            )
        }
    }

    // MARK: - 歌词获取（带磁盘缓存）

    func fetchLyrics(for song: SongItem) async -> [LyricLine] {
        if let cached = MediaCacheManager.shared.cachedLyrics(for: song) {
            let parts = cached.components(separatedBy: "\n---TRANS---\n")
            return LyricParser.parse(lrc: parts[0], translationLrc: parts.count > 1 ? parts[1] : nil)
        }

        var lrcText = ""
        var transText = ""

        switch song.platform {
        case .tx:
            if let pair = try? await fetchQQLyric(mid: song.songId) {
                lrcText = pair.0
                transText = pair.1
            }
        case .wy:
            if let pair = try? await fetchNetEaseLyric(id: song.songId) {
                lrcText = pair.0
                transText = pair.1
            }
        case .kw:
            if let text = try? await fetchKuwoLyric(rid: song.songId) {
                lrcText = text
            }
        case .mg:
            if let lrcURL = song.extraId, let url = URL(string: lrcURL),
               let (data, _) = try? await session.data(from: url),
               let text = String(data: data, encoding: .utf8) {
                lrcText = text
            }
        case .kg, .qs, .joox:
            break
        }

        lrcText = Self.cleanText(lrcText)
        transText = Self.cleanText(transText)

        if !lrcText.isEmpty {
            let payload = transText.isEmpty ? lrcText : "\(lrcText)\n---TRANS---\n\(transText)"
            MediaCacheManager.shared.saveLyrics(payload, for: song)
        }
        return LyricParser.parse(lrc: lrcText, translationLrc: transText.isEmpty ? nil : transText)
    }

    private func fetchQQLyric(mid: String) async throws -> (String, String) {
        let enc = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        var req = URLRequest(url: URL(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(enc)&format=json&nobase64=0")!, timeoutInterval: 6)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("", "") }
        let lrc = (root["lyric"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let trans = (root["trans"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return (lrc, trans)
    }

    private func fetchNetEaseLyric(id: String) async throws -> (String, String) {
        var req = URLRequest(url: URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1&tv=1")!, timeoutInterval: 6)
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("", "") }
        let lrc = ((root["lrc"] as? [String: Any])?["lyric"] as? String) ?? ""
        let trans = ((root["tlyric"] as? [String: Any])?["lyric"] as? String) ?? ""
        return (lrc, trans)
    }

    private func fetchKuwoLyric(rid: String) async throws -> String {
        let url = URL(string: "https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=\(rid)")!
        let (data, _) = try await session.data(from: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = root["data"] as? [String: Any],
              let list = d["lrclist"] as? [[String: Any]] else { return "" }
        return list.compactMap { item -> String? in
            guard let tStr = item["time"] as? String, let t = Double(tStr),
                  let line = item["lineLyric"] as? String else { return nil }
            let m = Int(t) / 60
            let s = t - Double(m * 60)
            return String(format: "[%02d:%05.2f]%@", m, s, line)
        }.joined(separator: "\n")
    }

    // MARK: - 强力文本与 URL 乱码清理（彻底根除 \u0026 / &amp; / &nbsp; / <em> 标签）

    nonisolated static func cleanText(_ input: String) -> String {
        var s = input
        // 1. 先处理双重或单重 Unicode 转义（如 \\u0026 / \u0026 / //u0026）
        s = s.replacingOccurrences(of: "//u0026", with: "&")
        s = s.replacingOccurrences(of: "\\\\u0026", with: "&")
        s = s.replacingOccurrences(of: "\\u0026", with: "&")
        if let regex = try? NSRegularExpression(pattern: #"\\{1,2}u([0-9a-fA-F]{4})"#) {
            let ns = s as NSString
            let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed()
            var mutable = s
            for m in matches {
                let hex = ns.substring(with: m.range(at: 1))
                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code),
                   let swiftRange = Range(m.range, in: mutable) {
                    mutable.replaceSubrange(swiftRange, with: String(Character(scalar)))
                }
            }
            s = mutable
        }

        // 2. 去掉搜索高亮 HTML 标签（如 <em>...</em>）
        if s.contains("<") {
            s = s.replacingOccurrences(of: #"</?em>"#, with: "", options: .regularExpression)
        }

        // 3. 多次解 HTML 实体（处理双重转义如 &amp;nbsp; / &amp;apos;）
        for _ in 0..<2 {
            s = s
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&#x27;", with: "'")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
        }

        // 4. 解十进制数字实体（如 &#38; -> &）
        if let numRegex = try? NSRegularExpression(pattern: #"&#(\d{2,5});"#) {
            let ns = s as NSString
            let matches = numRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed()
            var mutable = s
            for m in matches {
                let dec = ns.substring(with: m.range(at: 1))
                if let code = UInt32(dec), let scalar = UnicodeScalar(code),
                   let swiftRange = Range(m.range, in: mutable) {
                    mutable.replaceSubrange(swiftRange, with: String(Character(scalar)))
                }
            }
            s = mutable
        }

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func cleanURL(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\\\u0026", with: "&")
            .replacingOccurrences(of: "\\u0026", with: "&")
            .replacingOccurrences(of: "//u0026", with: "&")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func normalizeKuwoSingleQuotedJSON(_ raw: String) -> String {
        // 先转义原有双引号，再把单引号替换为标准 JSON 双引号
        let escapedDouble = raw.replacingOccurrences(of: "\"", with: "\\\"")
        return escapedDouble.replacingOccurrences(of: "'", with: "\"")
    }

    private nonisolated static func parseIntervalString(_ str: String?) -> TimeInterval {
        guard let str, !str.isEmpty else { return 0 }
        // 例如 "4分29秒" 或 "04:29"
        if str.contains("分") {
            let parts = str.replacingOccurrences(of: "秒", with: "").components(separatedBy: "分")
            let m = Double(parts.first ?? "0") ?? 0
            let s = parts.count > 1 ? (Double(parts[1]) ?? 0) : 0
            return m * 60 + s
        }
        if str.contains(":") {
            let parts = str.components(separatedBy: ":")
            if parts.count == 2 {
                return (Double(parts[0]) ?? 0) * 60 + (Double(parts[1]) ?? 0)
            }
        }
        return Double(str) ?? 0
    }
}
