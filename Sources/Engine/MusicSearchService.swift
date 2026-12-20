import Foundation

/// 多平台零登录公开搜索与 LRC 歌词引擎
/// 支持 QQ音乐(tx)、网易云(wy)、酷我(kw)、酷狗(kg)、咪咕(mg) 单平台或全平台并发聚合搜索
actor MusicSearchService {
    static let shared = MusicSearchService()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg)
    }()

    /// 聚合搜索（platform 为 nil 时并发搜五大平台并交叉混排去重）
    func search(keyword: String, platform: MusicPlatform?, limit: Int = 20) async -> [SongItem] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let platform {
            return await searchSinglePlatform(platform, keyword: trimmed, limit: limit)
        }

        // 并发搜索五大平台，优雅交叉混排，避免单一平台霸屏
        let targets: [MusicPlatform] = [.tx, .kw, .kg, .mg, .wy]
        let perPlatform = max(6, limit / 2)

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

    private func searchSinglePlatform(_ platform: MusicPlatform, keyword: String, limit: Int) async -> [SongItem] {
        switch platform {
        case .tx: return (try? await searchQQ(keyword: keyword, limit: limit)) ?? []
        case .wy: return (try? await searchNetEase(keyword: keyword, limit: limit)) ?? []
        case .kw: return (try? await searchKuwo(keyword: keyword, limit: limit)) ?? []
        case .kg: return (try? await searchKugou(keyword: keyword, limit: limit)) ?? []
        case .mg: return (try? await searchMigu(keyword: keyword, limit: limit)) ?? []
        case .qs, .joox: return []
        }
    }

    // MARK: - 1. QQ 音乐公开搜索

    private func searchQQ(keyword: String, limit: Int) async throws -> [SongItem] {
        let payload: [String: Any] = [
            "comm": ["ct": "19", "cv": "1859", "uin": "0"],
            "req": [
                "method": "DoSearchForQQMusicDesktop",
                "module": "music.search.SearchCgiService",
                "param": [
                    "grp": 1,
                    "num_per_page": limit,
                    "page_num": 1,
                    "query": keyword,
                    "search_type": 0
                ]
            ]
        ]
        var req = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reqObj = root["req"] as? [String: Any],
              let dataObj = reqObj["data"] as? [String: Any],
              let bodyObj = dataObj["body"] as? [String: Any],
              let songObj = bodyObj["song"] as? [String: Any],
              let list = songObj["list"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item -> SongItem? in
            guard let mid = item["mid"] as? String, !mid.isEmpty,
                  let title = item["name"] as? String else { return nil }
            let singers = (item["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " / ") ?? "未知歌手"
            let albumDict = item["album"] as? [String: Any]
            let albumName = (albumDict?["name"] as? String) ?? ""
            let albumMid = (albumDict?["mid"] as? String) ?? ""
            let cover = albumMid.isEmpty ? nil : "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg"
            let interval = TimeInterval((item["interval"] as? Int) ?? 0)
            return SongItem(
                songId: mid,
                platform: .tx,
                title: title,
                artist: singers,
                album: albumName,
                duration: interval,
                coverURL: cover,
                extraId: "\(item["id"] ?? "")",
                albumId: albumMid
            )
        }
    }

    // MARK: - 2. 网易云音乐公开搜索

    private func searchNetEase(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://music.163.com/api/cloudsearch/pc?s=\(enc)&type=1&limit=\(limit)&offset=0"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 10)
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
            guard let idNum = item["id"], let title = item["name"] as? String else { return nil }
            let artists = (item["ar"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " / ") ?? "未知歌手"
            let al = item["al"] as? [String: Any]
            let albumName = (al?["name"] as? String) ?? ""
            var pic = al?["picUrl"] as? String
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
                title: title,
                artist: artists,
                album: albumName,
                duration: dt,
                coverURL: pic
            )
        }
    }

    // MARK: - 3. 酷我音乐公开搜索

    private func searchKuwo(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://search.kuwo.cn/r.s?all=\(enc)&ft=music&itemset=web_2013&client=kt&pn=0&rn=\(limit)&rformat=json&encoding=utf8"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 10)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        // 酷我返回偶尔使用单引号，先尝试标准 JSON 解析，必要时规范化
        var jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if jsonObj == nil, let raw = String(data: data, encoding: .utf8) {
            let fixed = raw.replacingOccurrences(of: "'", with: "\"")
            if let d2 = fixed.data(using: .utf8) {
                jsonObj = try? JSONSerialization.jsonObject(with: d2) as? [String: Any]
            }
        }
        guard let root = jsonObj, let list = root["abslist"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> SongItem? in
            let rawId = (item["MUSICRID"] as? String) ?? (item["DC_TARGETID"] as? String) ?? ""
            let rid = rawId.replacingOccurrences(of: "MUSIC_", with: "")
            guard !rid.isEmpty else { return nil }
            let title = Self.decodeHTML((item["SONGNAME"] as? String) ?? (item["NAME"] as? String) ?? "")
            guard !title.isEmpty else { return nil }
            let artist = Self.decodeHTML((item["ARTIST"] as? String) ?? "未知歌手")
            let album = Self.decodeHTML((item["ALBUM"] as? String) ?? "")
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

    // MARK: - 4. 酷狗音乐公开搜索

    private func searchKugou(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://mobilecdn.kugou.com/api/v3/search/song?format=json&keyword=\(enc)&page=1&pagesize=\(limit)&showtype=1"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 10)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let info = dataObj["info"] as? [[String: Any]] else {
            return []
        }

        return info.compactMap { item -> SongItem? in
            let hash = (item["sqhash"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? (item["320hash"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? (item["hash"] as? String)
                ?? ""
            guard !hash.isEmpty else { return nil }
            let title = (item["songname"] as? String) ?? (item["filename"] as? String) ?? ""
            guard !title.isEmpty else { return nil }
            let artist = (item["singername"] as? String) ?? "未知歌手"
            let album = (item["album_name"] as? String) ?? ""
            let albumId = "\(item["album_id"] ?? "")"
            let duration = TimeInterval((item["duration"] as? Int) ?? 0)
            return SongItem(
                songId: hash,
                platform: .kg,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: nil,
                extraId: (item["hash"] as? String),
                albumId: albumId
            )
        }
    }

    // MARK: - 5. 咪咕音乐公开搜索

    private func searchMigu(keyword: String, limit: Int) async throws -> [SongItem] {
        let enc = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let urlStr = "https://pd.musicapp.migu.cn/MIGUM3.0/v1.0/content/search_all.do?text=\(enc)&pageNo=1&pageSize=\(limit)&searchSwitch=%7B%22song%22:1%7D"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 10)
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
            guard !songId.isEmpty, let title = item["name"] as? String else { return nil }
            let singers = (item["singers"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " / ") ?? "未知歌手"
            let albums = (item["albums"] as? [[String: Any]])?.first?["name"] as? String ?? ""
            let imgs = item["imgItems"] as? [[String: Any]]
            let cover = (imgs?.last?["img"] as? String) ?? (imgs?.first?["img"] as? String)
            let lyricUrl = item["lyricUrl"] as? String
            return SongItem(
                songId: songId,
                platform: .mg,
                title: title,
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

        if !lrcText.isEmpty {
            let payload = transText.isEmpty ? lrcText : "\(lrcText)\n---TRANS---\n\(transText)"
            MediaCacheManager.shared.saveLyrics(payload, for: song)
        }
        return LyricParser.parse(lrc: lrcText, translationLrc: transText.isEmpty ? nil : transText)
    }

    private func fetchQQLyric(mid: String) async throws -> (String, String) {
        let enc = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        var req = URLRequest(url: URL(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(enc)&format=json&nobase64=0")!, timeoutInterval: 8)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("", "") }
        let lrc = (root["lyric"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let trans = (root["trans"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return (lrc, trans)
    }

    private func fetchNetEaseLyric(id: String) async throws -> (String, String) {
        var req = URLRequest(url: URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1&tv=1")!, timeoutInterval: 8)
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

    private static func decodeHTML(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
