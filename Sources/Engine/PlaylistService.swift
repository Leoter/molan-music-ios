import Foundation

/// 各平台免登录官方「首页推荐歌单」与「歌单详情曲目」聚合引擎
/// - 支持 QQ音乐、网易云音乐、酷我音乐、酷狗音乐全官方直连（实测 HTTP 200）
/// - 内置 15 分钟内存缓存，切平台零延迟秒开，支持下拉强制刷新
actor PlaylistService {
    static let shared = PlaylistService()

    private struct CacheBox<T> {
        let value: T
        let expireAt: Date
    }

    private var listCache: [String: CacheBox<[RecommendedPlaylist]>] = [:]
    private var tracksCache: [String: CacheBox<[SongItem]>] = [:]
    private let ttl: TimeInterval = 15 * 60

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg)
    }()

    /// 获取推荐歌单列表（platform 为 nil 时并发拉取 QQ / 网易云 / 酷我 / 酷狗并交叉混排）
    func fetchRecommended(platform: MusicPlatform?, forceRefresh: Bool = false) async -> [RecommendedPlaylist] {
        let key = platform?.rawValue ?? "all"
        if !forceRefresh, let box = listCache[key], box.expireAt > Date() {
            return box.value
        }

        let result: [RecommendedPlaylist]
        if let platform {
            result = await fetchSinglePlatformPlaylists(platform)
        } else {
            let targets: [MusicPlatform] = [.tx, .wy, .kw, .kg]
            result = await withTaskGroup(of: (MusicPlatform, [RecommendedPlaylist]).self) { group in
                for p in targets {
                    group.addTask {
                        (p, await self.fetchSinglePlatformPlaylists(p))
                    }
                }
                var buckets: [MusicPlatform: [RecommendedPlaylist]] = [:]
                for await (p, list) in group {
                    buckets[p] = list
                }
                var merged: [RecommendedPlaylist] = []
                let maxRows = buckets.values.map(\.count).max() ?? 0
                for idx in 0..<maxRows {
                    for p in targets {
                        if let arr = buckets[p], idx < arr.count {
                            merged.append(arr[idx])
                        }
                    }
                }
                return merged
            }
        }

        if !result.isEmpty {
            listCache[key] = CacheBox(value: result, expireAt: Date().addingTimeInterval(ttl))
        }
        return result
    }

    /// 虚拟歌单 ID：网易云官方免登录每日推荐（POST /api/v3/discovery/recommend/songs）
    static let dailyRecommendPlaylistId = "__wy_daily_recommend__"

    static func makeDailyRecommendPlaylist() -> RecommendedPlaylist {
        let day = Calendar.current.component(.day, from: Date())
        let month = Calendar.current.component(.month, from: Date())
        return RecommendedPlaylist(
            playlistId: dailyRecommendPlaylistId,
            platform: .wy,
            title: "每日推荐 · \(month)月\(day)日",
            creator: "网易云每日更新",
            coverURL: nil,
            playCount: 0,
            trackCount: 30,
            summary: "每日自动更新的热门精选推荐，自动适配无损音源播放"
        )
    }

    /// 网易云官方免登录「每日推荐歌曲」
    func fetchNetEaseDailySongs(forceRefresh: Bool = false) async -> [SongItem] {
        let key = "wy-daily-songs"
        if !forceRefresh, let box = tracksCache[key], box.expireAt > Date() {
            return box.value
        }
        var req = URLRequest(url: URL(string: "https://music.163.com/api/v3/discovery/recommend/songs")!, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.httpBody = Data()
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await session.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = root["data"] as? [String: Any],
              let list = d["dailySongs"] as? [[String: Any]] else {
            return []
        }

        let songs: [SongItem] = list.compactMap { item in
            guard let idVal = item["id"], let rawTitle = item["name"] as? String else { return nil }
            let singers = (item["ar"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .map(MusicSearchService.cleanText)
                .joined(separator: " / ") ?? "未知歌手"
            let al = item["al"] as? [String: Any]
            let albumName = MusicSearchService.cleanText((al?["name"] as? String) ?? "")
            var pic = (al?["picUrl"] as? String).map(Self.httpsURL)
            if let p = pic, !p.isEmpty { pic = "\(p)?param=500y500" }
            let dt = TimeInterval((item["dt"] as? Int) ?? 0) / 1000.0
            return SongItem(
                songId: "\(idVal)",
                platform: .wy,
                title: MusicSearchService.cleanText(rawTitle),
                artist: singers,
                album: albumName,
                duration: dt,
                coverURL: pic
            )
        }

        if !songs.isEmpty {
            tracksCache[key] = CacheBox(value: songs, expireAt: Date().addingTimeInterval(ttl))
        }
        return songs
    }

    /// 获取某张推荐歌单内的完整曲目列表
    func fetchTracks(for playlist: RecommendedPlaylist, forceRefresh: Bool = false) async -> [SongItem] {
        if playlist.playlistId == Self.dailyRecommendPlaylistId {
            return await fetchNetEaseDailySongs(forceRefresh: forceRefresh)
        }
        let key = playlist.id
        if !forceRefresh, let box = tracksCache[key], box.expireAt > Date() {
            return box.value
        }

        let songs: [SongItem]
        switch playlist.platform {
        case .tx: songs = (try? await fetchQQTracks(dissId: playlist.playlistId)) ?? []
        case .wy: songs = (try? await fetchNetEaseTracks(id: playlist.playlistId)) ?? []
        case .kw: songs = (try? await fetchKuwoTracks(pid: playlist.playlistId)) ?? []
        case .kg: songs = (try? await fetchKugouTracks(specialId: playlist.playlistId)) ?? []
        default: songs = []
        }

        if !songs.isEmpty {
            tracksCache[key] = CacheBox(value: songs, expireAt: Date().addingTimeInterval(ttl))
        }
        return songs
    }

    private func fetchSinglePlatformPlaylists(_ platform: MusicPlatform) async -> [RecommendedPlaylist] {
        switch platform {
        case .tx: return (try? await fetchQQPlaylists()) ?? []
        case .wy: return (try? await fetchNetEasePlaylists()) ?? []
        case .kw: return (try? await fetchKuwoPlaylists()) ?? []
        case .kg: return (try? await fetchKugouPlaylists()) ?? []
        default: return []
        }
    }

    // MARK: - 1. QQ 音乐推荐歌单 & 详情

    private func fetchQQPlaylists() async throws -> [RecommendedPlaylist] {
        let payload: [String: Any] = [
            "comm": ["ct": 24],
            "recomPlaylist": [
                "method": "get_hot_recommend",
                "param": ["async": 1, "cmd": 2],
                "module": "playlist.HotRecommendServer"
            ]
        ]
        var req = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let recom = root["recomPlaylist"] as? [String: Any],
              let d = recom["data"] as? [String: Any],
              let list = d["v_hot"] as? [[String: Any]] else { return [] }

        return list.prefix(12).compactMap { item -> RecommendedPlaylist? in
            guard let idVal = item["content_id"], let rawTitle = item["title"] as? String else { return nil }
            let cover = (item["cover"] as? String).map(Self.httpsURL)
            let creator = MusicSearchService.cleanText((item["username"] as? String) ?? "QQ音乐精选")
            let playCount = Int64("\(item["listen_num"] ?? 0)") ?? 0
            return RecommendedPlaylist(
                playlistId: "\(idVal)",
                platform: .tx,
                title: MusicSearchService.cleanText(rawTitle),
                creator: creator,
                coverURL: cover,
                playCount: playCount,
                trackCount: 0
            )
        }
    }

    private func fetchQQTracks(dissId: String) async throws -> [SongItem] {
        let numId = Int64(dissId) ?? 0
        let payload: [String: Any] = [
            "comm": ["ct": 24],
            "req": [
                "module": "music.srfDissInfo.aiDissInfo",
                "method": "uniform_get_Dissinfo",
                "param": ["disstid": numId, "userinfo": 1, "tag": 1, "song_begin": 0, "song_num": 60]
            ]
        ]
        var req = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reqObj = root["req"] as? [String: Any],
              let d = reqObj["data"] as? [String: Any],
              let list = d["songlist"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> SongItem? in
            guard let mid = item["mid"] as? String, !mid.isEmpty else { return nil }
            let rawTitle = (item["title"] as? String) ?? (item["name"] as? String) ?? ""
            guard !rawTitle.isEmpty else { return nil }
            let singers = (item["singer"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .map(MusicSearchService.cleanText)
                .joined(separator: " / ") ?? "未知歌手"
            let album = item["album"] as? [String: Any]
            let albumName = MusicSearchService.cleanText((album?["name"] as? String) ?? "")
            let albumMid = (album?["mid"] as? String) ?? ""
            let cover = albumMid.isEmpty ? nil : "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg"
            let duration = TimeInterval((item["interval"] as? Int) ?? 0)
            return SongItem(
                songId: mid,
                platform: .tx,
                title: MusicSearchService.cleanText(rawTitle),
                artist: singers,
                album: albumName,
                duration: duration,
                coverURL: cover,
                albumId: albumMid
            )
        }
    }

    // MARK: - 2. 网易云音乐首页推荐歌单（personalized 免登录直连） & 详情

    private func fetchNetEasePlaylists() async throws -> [RecommendedPlaylist] {
        var req = URLRequest(url: URL(string: "https://music.163.com/api/personalized/playlist?limit=12")!, timeoutInterval: 8)
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["result"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> RecommendedPlaylist? in
            guard let idVal = item["id"], let rawTitle = item["name"] as? String else { return nil }
            var cover = (item["picUrl"] as? String).map(Self.httpsURL)
            if let c = cover, !c.isEmpty { cover = "\(c)?param=400y400" }
            let playCount = Int64((item["playCount"] as? Double) ?? 0)
            let trackCount = (item["trackCount"] as? Int) ?? 0
            let copywriter = (item["copywriter"] as? String) ?? ""
            return RecommendedPlaylist(
                playlistId: "\(idVal)",
                platform: .wy,
                title: MusicSearchService.cleanText(rawTitle),
                creator: "网易云每日推荐",
                coverURL: cover,
                playCount: playCount,
                trackCount: trackCount,
                summary: MusicSearchService.cleanText(copywriter)
            )
        }
    }

    private func fetchNetEaseTracks(id: String) async throws -> [SongItem] {
        var req = URLRequest(url: URL(string: "https://music.163.com/api/v6/playlist/detail?id=\(id)&n=60")!, timeoutInterval: 8)
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pl = root["playlist"] as? [String: Any],
              let tracks = pl["tracks"] as? [[String: Any]] else { return [] }

        return tracks.compactMap { item -> SongItem? in
            guard let idVal = item["id"], let rawTitle = item["name"] as? String else { return nil }
            let singers = (item["ar"] as? [[String: Any]])?
                .compactMap { $0["name"] as? String }
                .map(MusicSearchService.cleanText)
                .joined(separator: " / ") ?? "未知歌手"
            let al = item["al"] as? [String: Any]
            let albumName = MusicSearchService.cleanText((al?["name"] as? String) ?? "")
            var pic = (al?["picUrl"] as? String).map(Self.httpsURL)
            if let p = pic, !p.isEmpty { pic = "\(p)?param=500y500" }
            let dt = TimeInterval((item["dt"] as? Int) ?? 0) / 1000.0
            return SongItem(
                songId: "\(idVal)",
                platform: .wy,
                title: MusicSearchService.cleanText(rawTitle),
                artist: singers,
                album: albumName,
                duration: dt,
                coverURL: pic
            )
        }
    }

    // MARK: - 3. 酷我音乐推荐歌单 & 详情

    private func fetchKuwoPlaylists() async throws -> [RecommendedPlaylist] {
        var req = URLRequest(url: URL(string: "https://wapi.kuwo.cn/api/pc/classify/playlist/getRcmPlayList?loginUid=0&loginSid=0&appUid=76039576&pn=1&rn=12&order=hot")!, timeoutInterval: 8)
        req.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outer = root["data"] as? [String: Any],
              let list = outer["data"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> RecommendedPlaylist? in
            guard let idVal = item["id"], let rawTitle = item["name"] as? String else { return nil }
            let cover = (item["img"] as? String).map(Self.httpsURL)
            let creator = MusicSearchService.cleanText((item["uname"] as? String) ?? "酷我精选")
            let playCount = Int64("\(item["listencnt"] ?? 0)") ?? 0
            let total = Int("\(item["total"] ?? 0)") ?? 0
            return RecommendedPlaylist(
                playlistId: "\(idVal)",
                platform: .kw,
                title: MusicSearchService.cleanText(rawTitle),
                creator: creator,
                coverURL: cover,
                playCount: playCount,
                trackCount: total
            )
        }
    }

    private func fetchKuwoTracks(pid: String) async throws -> [SongItem] {
        let urlStr = "http://nplserver.kuwo.cn/pl.svc?op=getlistinfo&pid=\(pid)&pn=0&rn=60&encode=utf8&keyset=pl2012&identity=kuwo&pcmp4=1&vipver=MUSIC_9.0.5.0_W1&newver=1"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 8)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["musiclist"] as? [[String: Any]] else { return [] }

        return list.compactMap { item -> SongItem? in
            let rid = "\(item["id"] ?? "")"
            guard !rid.isEmpty, let rawTitle = item["name"] as? String else { return nil }
            let artist = MusicSearchService.cleanText((item["artist"] as? String) ?? "未知歌手")
            let album = MusicSearchService.cleanText((item["album"] as? String) ?? "")
            let duration = TimeInterval(Int("\(item["duration"] ?? 0)") ?? 0)
            let pic = (item["pic"] as? String).map(Self.httpsURL)
            return SongItem(
                songId: rid,
                platform: .kw,
                title: MusicSearchService.cleanText(rawTitle),
                artist: artist,
                album: album,
                duration: duration,
                coverURL: pic
            )
        }
    }

    // MARK: - 4. 酷狗音乐推荐歌单 & 详情

    private func fetchKugouPlaylists() async throws -> [RecommendedPlaylist] {
        var req = URLRequest(url: URL(string: "https://m.kugou.com/plist/index&json=true")!, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plist = root["plist"] as? [String: Any],
              let listObj = plist["list"] as? [String: Any],
              let info = listObj["info"] as? [[String: Any]] else { return [] }

        return info.prefix(12).compactMap { item -> RecommendedPlaylist? in
            guard let idVal = item["specialid"], let rawTitle = item["specialname"] as? String else { return nil }
            let rawImg = (item["imgurl"] as? String)?.replacingOccurrences(of: "{size}", with: "400")
            let cover = rawImg.map(Self.httpsURL)
            let creator = MusicSearchService.cleanText((item["username"] as? String) ?? "酷狗精选")
            let playCount = Int64("\(item["playcount"] ?? 0)") ?? 0
            let songCount = Int("\(item["songcount"] ?? 0)") ?? 0
            let intro = MusicSearchService.cleanText((item["intro"] as? String) ?? "")
            return RecommendedPlaylist(
                playlistId: "\(idVal)",
                platform: .kg,
                title: MusicSearchService.cleanText(rawTitle),
                creator: creator,
                coverURL: cover,
                playCount: playCount,
                trackCount: songCount,
                summary: intro
            )
        }
    }

    private func fetchKugouTracks(specialId: String) async throws -> [SongItem] {
        var req = URLRequest(url: URL(string: "https://m.kugou.com/plist/list/\(specialId)?json=true")!, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let l1 = root["list"] as? [String: Any],
              let l2 = l1["list"] as? [String: Any],
              let info = l2["info"] as? [[String: Any]] else { return [] }

        return info.prefix(60).compactMap { item -> SongItem? in
            let hash = (item["sqhash"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? (item["320hash"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? (item["hash"] as? String)
                ?? ""
            guard !hash.isEmpty else { return nil }
            let filename = MusicSearchService.cleanText((item["filename"] as? String) ?? "")
            guard !filename.isEmpty else { return nil }
            let parts = filename.components(separatedBy: " - ")
            let artist = parts.count >= 2 ? parts[0].trimmingCharacters(in: .whitespaces) : "未知歌手"
            let title = parts.count >= 2 ? parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces) : filename
            let duration = TimeInterval((item["duration"] as? Int) ?? 0)
            let albumId = "\(item["album_id"] ?? "")"
            return SongItem(
                songId: hash,
                platform: .kg,
                title: title,
                artist: artist,
                album: "",
                duration: duration,
                coverURL: nil,
                extraId: (item["hash"] as? String),
                albumId: albumId
            )
        }
    }

    private nonisolated static func httpsURL(_ raw: String) -> String {
        let cleaned = MusicSearchService.cleanURL(raw)
        if cleaned.hasPrefix("http://") {
            return cleaned.replacingOccurrences(of: "http://", with: "https://")
        }
        return cleaned
    }
}
