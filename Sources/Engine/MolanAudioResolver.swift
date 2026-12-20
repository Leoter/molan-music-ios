import Foundation

enum ResolverError: LocalizedError {
    case missingSongID(String)
    case unsupportedQuality(String)
    case invalidResponse(String)
    case rateLimited
    case allBackendsFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingSongID(let m): return m
        case .unsupportedQuality(let m): return m
        case .invalidResponse(let m): return m
        case .rateLimited: return "请求过于频繁，请稍后再试"
        case .allBackendsFailed(let m): return m
        }
    }
}

/// 纯 Swift 净化版墨澜 v2.4.0 音频直链解析引擎
/// - 彻底剥离原版阿拉伯语 VM 混淆与 `verify.php` 云端追踪
/// - 修复 4 大原版缺陷：星海平台识别 Bug、咪咕 HEAD 异常误判、网易云单点故障、加密流直接透传导致 AVPlayer 不可播
/// - 内置 20 分钟 500 条 URL 内存缓存 + 并发同键请求合并 + 3 req/s 滑动窗口限流 + 智能音质降级
actor MolanAudioResolver {
    static let shared = MolanAudioResolver()

    private struct CachedURL {
        let resolved: ResolvedAudio
        let expireAt: Date
    }

    private struct Backend {
        let name: String
        let fetch: @Sendable (SongItem, AudioQuality) async throws -> String
    }

    // 缓存与限流参数（对齐墨澜 v2.4.0 策略）
    private let cacheTTL: TimeInterval = 20 * 60
    private let maxCacheEntries = 500
    private let rateLimitMax = 3
    private let rateLimitWindow: TimeInterval = 1.0
    private let rateLimitMaxWait: TimeInterval = 1.5

    private var urlCache: [String: CachedURL] = [:]
    private var inFlight: [String: Task<ResolvedAudio, Error>] = [:]
    private var requestTimestamps: [Date] = []
    private var traces: [ResolveTraceEntry] = []

    // 星海主备域名与 4 分钟 Token 状态机
    private let xhPrimaryHost = "yy1.zddyr.top"
    private let xhBackupHost = "yy.zddyr.top"
    private var xhDeviceId: String = ""
    private var xhToken: String = ""
    private var xhTokenTime: Date = .distantPast
    private var xhLastRefresh: Date = .distantPast
    private let xhClientHeader = "XingHaiMusicSource/v3.2.19 (iOS)"

    private let haitangHosts = [
        "https://musicserver.haitangw.cc/v1/",
        "https://qt.haitangw.net/v1/"
    ]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    // MARK: - 公开接口

    func resolve(
        song: SongItem,
        quality: AudioQuality,
        autoFallback: Bool,
        customScripts: [CustomLXScript],
        customPriority: CustomScriptPriority
    ) async throws -> ResolvedAudio {
        let qualities = autoFallback ? quality.fallbackChain : [quality]
        var lastError: Error = ResolverError.allBackendsFailed("无可用音源后端")

        for tryQuality in qualities {
            let cacheKey = "\(song.platform.rawValue)-\(song.songId)-\(tryQuality.rawValue)"
            if let hit = getCached(key: cacheKey) {
                return ResolvedAudio(
                    url: hit.url,
                    backendName: hit.backendName,
                    requestedQuality: quality,
                    actualQuality: hit.actualQuality,
                    latencyMs: 0,
                    fromCache: true,
                    fromCustomScript: hit.fromCustomScript,
                    headers: hit.headers
                )
            }

            if let running = inFlight[cacheKey] {
                return try await running.value
            }

            let task = Task<ResolvedAudio, Error> {
                try await self.executeResolve(
                    song: song,
                    requestedQuality: quality,
                    targetQuality: tryQuality,
                    customScripts: customScripts,
                    customPriority: customPriority
                )
            }
            inFlight[cacheKey] = task
            defer { inFlight.removeValue(forKey: cacheKey) }

            do {
                let result = try await task.value
                setCached(key: cacheKey, value: result)
                MediaCacheManager.shared.refreshUsage(urlCacheCount: urlCache.count)
                return result
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError
    }

    func recentTraces() -> [ResolveTraceEntry] {
        traces
    }

    func clearURLCache() {
        urlCache.removeAll()
        MediaCacheManager.shared.refreshUsage(urlCacheCount: 0)
    }

    func clearTraces() {
        traces.removeAll()
    }

    func cachedURLCount() -> Int {
        purgeExpiredCache()
        return urlCache.count
    }

    // MARK: - 调度与限流

    private func executeResolve(
        song: SongItem,
        requestedQuality: AudioQuality,
        targetQuality: AudioQuality,
        customScripts: [CustomLXScript],
        customPriority: CustomScriptPriority
    ) async throws -> ResolvedAudio {
        try await acquireRateSlot()
        let enabledScripts = customScripts.filter(\.isEnabled)
        var errors: [String] = []

        if customPriority == .customFirst, !enabledScripts.isEmpty {
            if let custom = await tryCustomScripts(enabledScripts, song: song, requested: requestedQuality, target: targetQuality, errors: &errors) {
                return custom
            }
        }

        if let builtIn = await tryBuiltInBackends(song: song, requested: requestedQuality, target: targetQuality, errors: &errors) {
            return builtIn
        }

        if customPriority == .builtInFirst, !enabledScripts.isEmpty {
            if let custom = await tryCustomScripts(enabledScripts, song: song, requested: requestedQuality, target: targetQuality, errors: &errors) {
                return custom
            }
        }

        throw ResolverError.allBackendsFailed("全部后端解析失败（\(targetQuality.shortBadge)）：\n" + errors.prefix(4).joined(separator: "\n"))
    }

    private func tryCustomScripts(
        _ scripts: [CustomLXScript],
        song: SongItem,
        requested: AudioQuality,
        target: AudioQuality,
        errors: inout [String]
    ) async -> ResolvedAudio? {
        for script in scripts {
            let start = Date()
            do {
                let url = try await LXScriptBridge.shared.resolveMusicURL(script: script, song: song, quality: target)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                appendTrace(ResolveTraceEntry(
                    platform: song.platform, songTitle: song.title, songId: song.songId,
                    quality: target, backendName: "自定义·\(script.name)",
                    succeeded: true, latencyMs: ms, message: "命中直链"
                ))
                return ResolvedAudio(
                    url: url,
                    backendName: "自定义·\(script.name)",
                    requestedQuality: requested,
                    actualQuality: target,
                    latencyMs: ms,
                    fromCache: false,
                    fromCustomScript: true
                )
            } catch {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                errors.append("自定义·\(script.name): \(error.localizedDescription)")
                appendTrace(ResolveTraceEntry(
                    platform: song.platform, songTitle: song.title, songId: song.songId,
                    quality: target, backendName: "自定义·\(script.name)",
                    succeeded: false, latencyMs: ms, message: error.localizedDescription
                ))
            }
        }
        return nil
    }

    private func tryBuiltInBackends(
        song: SongItem,
        requested: AudioQuality,
        target: AudioQuality,
        errors: inout [String]
    ) async -> ResolvedAudio? {
        let backends = backendsFor(platform: song.platform, quality: target)
        for backend in backends {
            let start = Date()
            do {
                let url = try await backend.fetch(song, target)
                guard url.lowercased().hasPrefix("http") else {
                    throw ResolverError.invalidResponse("返回了无效链接")
                }
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                appendTrace(ResolveTraceEntry(
                    platform: song.platform, songTitle: song.title, songId: song.songId,
                    quality: target, backendName: backend.name,
                    succeeded: true, latencyMs: ms, message: "命中直链"
                ))
                return ResolvedAudio(
                    url: url,
                    backendName: backend.name,
                    requestedQuality: requested,
                    actualQuality: target,
                    latencyMs: ms,
                    fromCache: false,
                    fromCustomScript: false
                )
            } catch {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                errors.append("\(backend.name): \(error.localizedDescription)")
                appendTrace(ResolveTraceEntry(
                    platform: song.platform, songTitle: song.title, songId: song.songId,
                    quality: target, backendName: backend.name,
                    succeeded: false, latencyMs: ms, message: error.localizedDescription
                ))
            }
        }
        return nil
    }

    private func acquireRateSlot() async throws {
        let deadline = Date().addingTimeInterval(rateLimitMaxWait)
        while true {
            let now = Date()
            requestTimestamps.removeAll { now.timeIntervalSince($0) >= rateLimitWindow }
            if requestTimestamps.count < rateLimitMax {
                requestTimestamps.append(now)
                return
            }
            let oldest = requestTimestamps[0]
            let waitSec = rateLimitWindow - now.timeIntervalSince(oldest) + 0.02
            if Date().addingTimeInterval(waitSec) > deadline {
                throw ResolverError.rateLimited
            }
            try await Task.sleep(nanoseconds: UInt64(max(0.02, waitSec) * 1_000_000_000))
        }
    }

    private func getCached(key: String) -> ResolvedAudio? {
        guard let item = urlCache[key] else { return nil }
        if item.expireAt > Date() {
            return item.resolved
        }
        urlCache.removeValue(forKey: key)
        return nil
    }

    private func setCached(key: String, value: ResolvedAudio) {
        urlCache[key] = CachedURL(resolved: value, expireAt: Date().addingTimeInterval(cacheTTL))
        if urlCache.count > maxCacheEntries {
            purgeExpiredCache()
            while urlCache.count > maxCacheEntries {
                if let oldest = urlCache.min(by: { $0.value.expireAt < $1.value.expireAt })?.key {
                    urlCache.removeValue(forKey: oldest)
                } else {
                    break
                }
            }
        }
    }

    private func purgeExpiredCache() {
        let now = Date()
        urlCache = urlCache.filter { $0.value.expireAt > now }
    }

    private func appendTrace(_ entry: ResolveTraceEntry) {
        traces.insert(entry, at: 0)
        if traces.count > 120 {
            traces.removeLast(traces.count - 120)
        }
    }

    // MARK: - 各平台后端调度表（完整还原 v2.4.0 + 修复优化）

    private func backendsFor(platform: MusicPlatform, quality: AudioQuality) -> [Backend] {
        switch platform {
        case .tx:
            var list: [Backend] = [
                Backend(name: "落月 v2") { song, q in try await self.fetchVkeys(version: "v2", mid: song.songId, quality: q) },
                Backend(name: "落月 v3") { song, q in try await self.fetchVkeys(version: "v3", mid: song.songId, quality: q) },
                Backend(name: "云记QQ(海堂)") { song, q in try await self.fetchHaitang(source: "tx", rid: song.songId, level: self.haitangLevel(q)) },
                Backend(name: "baimusic QQ") { song, q in try await self.fetchBaiMusicQQ(mid: song.songId, quality: q) },
                Backend(name: "QMCv2 明文") { song, q in try await self.fetchMolanQMCPlain(mid: song.songId, quality: q) }
            ]
            if quality == .atmosPlus {
                list.insert(Backend(name: "落月 v2·全景声降级") { song, _ in
                    try await self.fetchVkeys(version: "v2", mid: song.songId, quality: .atmos)
                }, at: 2)
            }
            if quality == .k128 {
                list.append(Backend(name: "落月 v2·试听兜底") { song, _ in
                    try await self.fetchVkeysRaw(version: "v2", mid: song.songId, qualityNum: 6).url
                })
            }
            return list

        case .wy:
            return [
                Backend(name: "ikun 网易云") { song, q in try await self.fetchWWWWeb(source: "wy", id: song.songId, quality: q.rawValue) },
                // 修复原版单点故障：增补云记海堂网易云兜底
                Backend(name: "云记网易(海堂)") { song, q in try await self.fetchHaitang(source: "wy", rid: song.songId, level: self.haitangLevel(q)) }
            ]

        case .kw:
            var list: [Backend] = [
                Backend(name: "酷我官方 nmobi") { song, q in try await self.fetchKuwoOfficial(rid: song.songId, quality: q) }
            ]
            if [.atmos, .atmosPlus, .master].contains(quality) {
                list.append(Backend(name: "酷我高音质流媒体") { song, q in
                    let mapped = (q == .flac24bit ? "flac" : q.rawValue)
                    let encoded = song.songId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? song.songId
                    return "http://175.27.166.236:8928/kwstream?id=\(encoded)&level=\(mapped)&stream=1"
                })
                list.append(Backend(name: "海堂 KW 高音质") { song, q in
                    try await self.fetchHaitang(source: "kw", rid: song.songId, level: q.rawValue)
                })
            } else {
                list.append(Backend(name: "云记 KW(海堂)") { song, q in
                    try await self.fetchHaitang(source: "kw", rid: song.songId, level: self.haitangLevel(q))
                })
                list.append(Backend(name: "ikun KW 备用") { song, q in
                    try await self.fetchWWWWeb(source: "kw", id: song.songId, quality: q.rawValue)
                })
            }
            return list

        case .kg:
            return [
                Backend(name: "海堂 KG") { song, q in try await self.fetchHaitang(source: "kg", rid: song.songId, level: self.kugouHaitangLevel(q)) },
                Backend(name: "白姬 KG") { song, q in try await self.fetchBaijiKG(hash: song.songId, quality: q) },
                Backend(name: "星海 KG") { song, q in try await self.fetchXingHaiKG(song: song, quality: q) }
            ]

        case .mg:
            return [
                Backend(name: "咪咕官方 v2.4") { song, q in
                    let raw = try await self.fetchMiguOfficialBase(songId: song.songId)
                    return await self.upgradeMiguQualityURL(raw, target: q)
                },
                Backend(name: "星海咪咕") { song, q in
                    let raw = try await self.fetchXingHaiMiguBase(song: song)
                    return await self.upgradeMiguQualityURL(raw, target: q)
                },
                Backend(name: "云记咪咕(海堂)") { song, q in
                    let raw = try await self.fetchHaitang(source: "mg", rid: song.songId, level: "standard")
                    return await self.upgradeMiguQualityURL(raw, target: q)
                }
            ]

        case .qs:
            return [
                Backend(name: "汽水明文主接口") { song, q in try await self.fetchMolanQishui(id: song.songId, quality: q) },
                Backend(name: "星海汽水主线路") { song, q in try await self.fetchXingHaiQishui(song: song, quality: q, host: self.xhPrimaryHost, allowFallback: true) },
                Backend(name: "星海汽水备用线路") { song, q in try await self.fetchXingHaiQishui(song: song, quality: q, host: self.xhBackupHost, allowFallback: false) }
            ]

        case .joox:
            return [
                Backend(name: "JOOX 解析接口") { song, q in try await self.fetchMolanJoox(mid: song.songId, quality: q) }
            ]
        }
    }

    // MARK: - 通用 HTTP 工具

    private func requestJSON(
        urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        jsonBody: [String: Any]? = nil,
        rawBody: Data? = nil,
        timeout: TimeInterval = 12
    ) async throws -> (statusCode: Int, json: [String: Any]) {
        guard let url = URL(string: urlString) else {
            throw ResolverError.invalidResponse("无效 URL")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let jsonBody {
            req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        } else if let rawBody {
            req.httpBody = rawBody
        }

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ResolverError.invalidResponse("响应不是有效 JSON (HTTP \(status))")
        }
        return (status, obj)
    }

    // MARK: - 具体后端实现

    private nonisolated func vkeysQualityNumber(_ q: AudioQuality) -> Int? {
        switch q {
        case .k128: return 6
        case .k320: return 8
        case .flac: return 10
        case .flac24bit, .hires: return 11
        case .atmos: return 13
        case .atmosPlus: return 16
        case .master: return 14
        }
    }

    private func fetchVkeysRaw(version: String, mid: String, qualityNum: Int) async throws -> (url: String, tag: String, kbps: Int) {
        let base = version == "v2"
            ? "https://api.vkeys.cn/v2/music/tencent/geturl"
            : "https://api.vkeys.cn/music/tencent/song/link"
        let encMid = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        let (_, json) = try await requestJSON(
            urlString: "\(base)?mid=\(encMid)&quality=\(qualityNum)",
            headers: [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                "Accept": "application/json, text/plain, */*"
            ]
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? -1)") ?? -1
        let ok = version == "v2" ? (code == 200) : (code == 0)
        guard ok, let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty else {
            let msg = (json["message"] as? String) ?? (json["msg"] as? String) ?? "code=\(code)"
            throw ResolverError.invalidResponse(msg)
        }
        let tag = "\(data["quality"] ?? "")"
        let kbps = (data["kbps"] as? Int) ?? Int("\(data["kbps"] ?? 0)") ?? 0
        return (url, tag, kbps)
    }

    private func fetchVkeys(version: String, mid: String, quality: AudioQuality) async throws -> String {
        guard let qNum = vkeysQualityNumber(quality) else {
            throw ResolverError.unsupportedQuality("不支持 \(quality.shortBadge)")
        }
        let res = try await fetchVkeysRaw(version: version, mid: mid, qualityNum: qNum)
        let isTrial = res.tag.contains("试听") || res.url.range(of: #"/RS0\d"#, options: .regularExpression) != nil || (res.kbps > 0 && res.kbps < 64)
        if isTrial {
            throw ResolverError.invalidResponse("该曲仅返回试听片段")
        }
        // 母带真伪交叉校验
        let isTrueMaster = res.tag.contains("母带") || res.kbps >= 3000 || res.url.range(of: #"/AI0\d"#, options: .regularExpression) != nil
        if quality == .master && !isTrueMaster {
            let alt = version == "v2" ? "v3" : "v2"
            if let altRes = try? await fetchVkeysRaw(version: alt, mid: mid, qualityNum: qNum) {
                let altMaster = altRes.tag.contains("母带") || altRes.kbps >= 3000 || altRes.url.range(of: #"/AI0\d"#, options: .regularExpression) != nil
                if altMaster { return altRes.url }
            }
        }
        return res.url
    }

    private nonisolated func haitangLevel(_ q: AudioQuality) -> String {
        switch q {
        case .k128: return "standard"
        case .k320: return "exhigh"
        case .flac: return "lossless"
        case .flac24bit, .hires, .atmos: return "hires"
        case .atmosPlus: return "sur"
        case .master: return "jymaster"
        }
    }

    private nonisolated func kugouHaitangLevel(_ q: AudioQuality) -> String {
        switch q {
        case .k128: return "standard"
        case .k320: return "exhigh"
        case .flac: return "lossless"
        case .flac24bit, .hires: return "hires"
        case .atmos, .atmosPlus: return "atmos"
        case .master: return "clear"
        }
    }

    private func fetchHaitang(source: String, rid: String, level: String) async throws -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let reqId = "qm-muwat0on-" + String((0..<10).compactMap { _ in chars.randomElement() })
        var errs: [String] = []
        for host in haitangHosts {
            do {
                let (status, json) = try await requestJSON(
                    urlString: "\(host)music/resolve-url",
                    method: "POST",
                    headers: [
                        "Content-Type": "application/json",
                        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                        "x-request-id": reqId
                    ],
                    jsonBody: ["source": source, "rid": rid, "level": level],
                    timeout: 10
                )
                if let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty {
                    return url
                }
                let msg = (json["message"] as? String) ?? (json["msg"] as? String) ?? "HTTP \(status)"
                errs.append(msg)
            } catch {
                errs.append(error.localizedDescription)
            }
        }
        throw ResolverError.invalidResponse(errs.joined(separator: " | "))
    }

    private func fetchBaiMusicQQ(mid: String, quality: AudioQuality) async throws -> String {
        let mapped = (quality == .hires) ? "flac24bit" : quality.rawValue
        let plain = #"{"mid":"\#(mid)","quality":"\#(mapped)"}"#
        let encrypted = BaiMusicCrypto.encryptPayload(plain)
        let sig = BaiMusicCrypto.signBase64Body(encrypted)

        let (_, json) = try await requestJSON(
            urlString: "http://106.55.0.102/baimusic/qqhoturl.php",
            method: "POST",
            headers: [
                "User-Agent": "Mozilla/5.0 (Linux; Android 15; V2453A) AppleWebKit/537.36 Chrome/141.0 Mobile Safari/537.36",
                "Accept": "*/*",
                "Accept-Language": "zh-CN,zh;q=0.9",
                "Content-Type": "application/octet-stream",
                "X-Sig": sig
            ],
            rawBody: Data(encrypted.utf8),
            timeout: 12
        )
        guard let cipherField = json["d"] as? String,
              let plainResp = BaiMusicCrypto.decryptResponse(cipherField),
              let respData = plainResp.data(using: .utf8),
              let inner = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let url = inner["url"] as? String, !url.isEmpty else {
            let err = (json["error"] as? String) ?? "解密失败或无链接"
            throw ResolverError.invalidResponse(err)
        }
        return url
    }

    private func fetchMolanQMCPlain(mid: String, quality: AudioQuality) async throws -> String {
        let levelMap: [AudioQuality: String] = [
            .k128: "standard", .k320: "exhigh", .flac: "lossless",
            .flac24bit: "hires", .hires: "hires",
            .atmos: "zpyz", .atmosPlus: "zpqj", .master: "jymaster"
        ]
        guard let lvl = levelMap[quality] else {
            throw ResolverError.unsupportedQuality("不支持 \(quality.shortBadge)")
        }
        let encMid = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        let (_, json) = try await requestJSON(
            urlString: "http://molan.guoyue2010.cn/qmc.php?id=\(encMid)&level=\(lvl)",
            headers: ["X-API-key": "molan", "Accept": "application/json"],
            timeout: 12
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? 0)") ?? 0
        guard code == 200, let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty else {
            throw ResolverError.invalidResponse((json["msg"] as? String) ?? "code=\(code)")
        }
        // 标准 AVPlayer 无法直接播放带 ekey 的 QMCv2 加密文件，主动跳过交给下一个明文后端
        if let ekey = data["ekey"] as? String, !ekey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ResolverError.invalidResponse("返回 QMCv2 加密流，自动转明文源")
        }
        return url
    }

    private func fetchWWWWeb(source: String, id: String, quality: String) async throws -> String {
        let (_, json) = try await requestJSON(
            urlString: "https://c.wwwweb.top/music/url",
            method: "POST",
            headers: [
                "Content-Type": "application/json",
                "User-Agent": "lx-music-request/2.9.0",
                "X-Api-Key": ""
            ],
            jsonBody: ["source": source, "musicId": id, "quality": quality],
            timeout: 10
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? -1)") ?? -1
        if code == 200, let url = json["url"] as? String, !url.isEmpty {
            return url
        }
        if code == 403 { throw ResolverError.invalidResponse("鉴权失败 (403)") }
        if code == 429 { throw ResolverError.invalidResponse("请求过速 (429)") }
        throw ResolverError.invalidResponse((json["message"] as? String) ?? "获取失败 (code=\(code))")
    }

    private func fetchKuwoOfficial(rid: String, quality: AudioQuality) async throws -> String {
        let brMap: [AudioQuality: String] = [
            .k128: "128kmp3", .k320: "320kmp3", .flac: "2000kflac",
            .flac24bit: "4000kflac", .hires: "4000kflac",
            .atmos: "20201kmflac", .atmosPlus: "20501kmflac", .master: "20900kmflac"
        ]
        guard let br = brMap[quality] else {
            throw ResolverError.unsupportedQuality("不支持 \(quality.shortBadge)")
        }
        let encRid = rid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? rid
        let urlStr = "https://nmobi.kuwo.cn/mobi.s?f=web&user=0&source=kwplayerhd_ar_6.6.6.6_tianbao_T1A_qirui.apk&type=convert_url_with_sign&rid=\(encRid)&br=\(br)"
        let (_, json) = try await requestJSON(
            urlString: urlStr,
            headers: ["User-Agent": "okhttp/4.9.0", "Accept": "application/json"],
            timeout: 12
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? 0)") ?? 0
        guard code == 200, let data = json["data"] as? [String: Any], let url = data["url"] as? String, url.lowercased().hasPrefix("http") else {
            throw ResolverError.invalidResponse((json["msg"] as? String) ?? "code=\(code)")
        }
        let fmt = (data["format"] as? String)?.lowercased() ?? ""
        let ekey = (data["ekey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if ["mflac", "mgg", "mmp4"].contains(fmt) || !ekey.isEmpty {
            throw ResolverError.invalidResponse("返回加密格式 \(fmt)，自动转明文源")
        }
        return url
    }

    private func fetchBaijiKG(hash: String, quality: AudioQuality) async throws -> String {
        let allowed: [AudioQuality: String] = [.k128: "128k", .k320: "320k", .flac: "flac"]
        guard let q = allowed[quality] else {
            throw ResolverError.unsupportedQuality("仅支持 128k/320k/flac")
        }
        let enc = hash.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? hash
        let (_, json) = try await requestJSON(
            urlString: "http://103.79.184.97/api/music/url?source=kg&songId=\(enc)&quality=\(q)&key=MOLAN-BAIJI",
            headers: ["User-Agent": "Mozilla/5.0", "X-Card-Key": "MOLAN-BAIJI"],
            timeout: 10
        )
        if let url = json["url"] as? String, !url.isEmpty { return url }
        if let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty { return url }
        throw ResolverError.invalidResponse("无数据")
    }

    // MARK: - 星海 Token 状态机与接口

    private func ensureXingHaiToken(force: Bool = false) async throws -> String {
        if !force, !xhToken.isEmpty, Date().timeIntervalSince(xhTokenTime) <= 240 {
            return xhToken
        }
        if xhDeviceId.isEmpty {
            let rand = String(Int.random(in: 100000...999999))
            xhDeviceId = "lx-online-\(rand)\(Int(Date().timeIntervalSince1970) % 10000)"
        }
        let encDev = xhDeviceId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? xhDeviceId
        let hosts = [xhPrimaryHost, xhBackupHost]
        for host in hosts {
            if let (_, json) = try? await requestJSON(
                urlString: "https://\(host)/lx/api/token.php?device_id=\(encDev)",
                headers: ["User-Agent": "lx-music", "X-Client": xhClientHeader],
                timeout: 6
            ), let data = json["data"] as? [String: Any], let token = data["token"] as? String, !token.isEmpty {
                xhToken = token
                xhTokenTime = Date()
                return token
            }
        }
        throw ResolverError.invalidResponse("获取星海令牌失败")
    }

    private func requestXingHai(params: [String: String], host: String? = nil, allowFallback: Bool = true, retried: Bool = false) async throws -> [String: Any] {
        let token = try await ensureXingHaiToken()
        let query = params.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")

        let primary = host ?? xhPrimaryHost
        var candidateHosts = [primary]
        if allowFallback && primary == xhPrimaryHost {
            candidateHosts.append(xhBackupHost)
        }

        var lastError: Error = ResolverError.invalidResponse("星海请求失败")
        for h in candidateHosts {
            do {
                let (status, json) = try await requestJSON(
                    urlString: "https://\(h)/lx/api/?\(query)",
                    headers: [
                        "User-Agent": "lx-music",
                        "X-Token": token,
                        "X-Client": xhClientHeader
                    ],
                    timeout: 10
                )
                if status >= 500 {
                    lastError = ResolverError.invalidResponse("HTTP \(status)")
                    continue
                }
                if !retried, let auth = json["auth"] as? [String: Any] {
                    let devBad = (auth["device_id"] as? String) == "untrusted-token"
                    let tkErr = (auth["tk_error"] as? Bool) == true
                    let mismatch = (auth["tk_mismatch"] as? Bool) == true && Date().timeIntervalSince(xhLastRefresh) >= 30
                    if devBad || tkErr || mismatch {
                        xhLastRefresh = Date()
                        xhToken = ""
                        _ = try await ensureXingHaiToken(force: true)
                        return try await requestXingHai(params: params, host: host, allowFallback: allowFallback, retried: true)
                    }
                }
                let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? 0)") ?? 0
                guard code == 200 else {
                    throw ResolverError.invalidResponse((json["msg"] as? String) ?? (json["message"] as? String) ?? "HTTP \(status)")
                }
                return json
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func fetchXingHaiKG(song: SongItem, quality: AudioQuality) async throws -> String {
        let mapped = (quality == .flac24bit || quality == .atmosPlus) ? "flac" : quality.rawValue
        let json = try await requestXingHai(params: [
            "source": "kg",
            "quality": mapped,
            "songmid": song.songId,
            "albumId": song.albumId ?? "",
            "mainHash": song.songId,
            "hash": song.songId
        ])
        if let url = json["url"] as? String, !url.isEmpty { return url }
        if let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty { return url }
        throw ResolverError.invalidResponse("无数据")
    }

    private func fetchXingHaiMiguBase(song: SongItem) async throws -> String {
        let cleanId = song.songId.replacingOccurrences(of: "mg_", with: "")
        let json = try await requestXingHai(params: [
            "source": "migu",
            "name": song.title,
            "singer": song.artist,
            "songmid": cleanId,
            "albumName": song.album,
            "quality": "128k"
        ])
        if let url = json["url"] as? String, !url.isEmpty { return url }
        if let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty { return url }
        throw ResolverError.invalidResponse("未返回链接")
    }

    private func fetchXingHaiQishui(song: SongItem, quality: AudioQuality, host: String, allowFallback: Bool) async throws -> String {
        let json = try await requestXingHai(params: [
            "source": "qs",
            "name": song.title,
            "singer": song.artist,
            "songmid": song.songId,
            "albumName": song.album,
            "quality": quality.rawValue
        ], host: host, allowFallback: allowFallback)
        let data = (json["data"] as? [String: Any]) ?? [:]
        let candidates = [data["url"], data["stream_url"], json["url"], json["stream_url"]].compactMap { $0 as? String }
        for cand in candidates {
            let lower = cand.lowercased()
            if lower.contains("douyinvod") || lower.contains("/video/tos/") { continue }
            if lower.contains("/lx/api/redirect.php") || lower.contains("/stream?url=") || lower.contains("zddyr.top") {
                var finalURL = cand
                if let key = (data["key"] as? String) ?? (json["key"] as? String), !key.isEmpty, !finalURL.contains("key=") {
                    let sep = finalURL.contains("?") ? "&" : "?"
                    finalURL += "\(sep)key=\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)"
                }
                return finalURL
            }
        }
        throw ResolverError.invalidResponse("未返回可播放解密代理链接")
    }

    // MARK: - 咪咕官方 v2.4 + CDN 路径升音质（修复超时误判 Bug）

    private func fetchMiguOfficialBase(songId: String) async throws -> String {
        let clean = songId.replacingOccurrences(of: "mg_", with: "")
        for tone in ["HQ", "PQ"] {
            let randHex = (0..<32).map { _ in String(Int.random(in: 0..<16), radix: 16) }.joined()
            let enc = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clean
            if let (_, json) = try? await requestJSON(
                urlString: "https://app.c.nf.migu.cn/MIGUM2.0/strategy/listen-url/v2.4?netType=01&resourceType=E&songId=\(enc)&toneFlag=\(tone)",
                headers: [
                    "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                    "channel": "014000D",
                    "token": "",
                    "aversionid": randHex
                ],
                timeout: 8
            ), "\(json["code"] ?? "")" == "000000" {
                if let found = extractURLRecursively(json["data"]) ?? extractURLRecursively(json) {
                    return found
                }
            }
        }
        throw ResolverError.invalidResponse("咪咕官方未返回链接")
    }

    private func extractURLRecursively(_ obj: Any?, depth: Int = 0) -> String? {
        guard depth <= 5, let obj else { return nil }
        if let str = obj as? String, str.lowercased().hasPrefix("http") { return str }
        if let dict = obj as? [String: Any] {
            for k in ["playUrl", "url", "musicUrl", "play_url", "src"] {
                if let found = extractURLRecursively(dict[k], depth: depth + 1) { return found }
            }
        }
        return nil
    }

    private func rewriteMiguURL(_ original: String, quality: AudioQuality) -> String {
        let map: [AudioQuality: (dir: String, ext: String)] = [
            .k128: ("标清高清/MP3_128_16_Stero", ".mp3"),
            .k320: ("标清高清/MP3_320_16_Stero", ".mp3"),
            .flac: ("歌曲下载/flac", ".flac"),
            .flac24bit: ("歌曲下载/flac_24bit", ".flac"),
            .hires: ("歌曲下载/flac_24bit", ".flac"),
            .atmos: ("歌曲下载/wav_3d", ".wav"),
            .master: ("歌曲下载/wav_32bit", ".wav")
        ]
        guard let target = map[quality] else { return original }
        let decoded = original.removingPercentEncoding ?? original
        let base = decoded.components(separatedBy: "?").first ?? decoded
        let pattern = #"(?:标清高清|歌曲下载)/(?:MP3_(?:128|320)_16_Stero|flac(?:_24bit)?|wav_3d|wav_32bit)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return original }
        let range = NSRange(base.startIndex..., in: base)
        guard regex.firstMatch(in: base, range: range) != nil else { return original }
        var replaced = regex.stringByReplacingMatches(in: base, range: range, withTemplate: target.dir)
        if let extRegex = try? NSRegularExpression(pattern: #"\.(?:mp3|m4a|flac|wav)$"#, options: .caseInsensitive) {
            let r2 = NSRange(replaced.startIndex..., in: replaced)
            replaced = extRegex.stringByReplacingMatches(in: replaced, range: r2, withTemplate: target.ext)
        }
        return replaced.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? original
    }

    private func upgradeMiguQualityURL(_ baseURL: String, target: AudioQuality) async -> String {
        let chain: [AudioQuality]
        switch target {
        case .master: chain = [.master, .flac, .k320, .k128]
        case .atmos, .atmosPlus: chain = [.atmos, .flac, .k320, .k128]
        case .hires, .flac24bit: chain = [.hires, .flac, .k320, .k128]
        case .flac: chain = [.flac, .k320, .k128]
        case .k320: chain = [.k320, .k128]
        case .k128: chain = [.k128]
        }

        for q in chain {
            let candidate = rewriteMiguURL(baseURL, quality: q)
            if candidate == baseURL { return candidate }
            if q == chain.last { return candidate }
            if await probeHeadReachable(candidate) { return candidate }
        }
        return baseURL
    }

    /// 修复原版超时返回 true 的 Bug：仅明确 200..<400 才判定该高音质存在
    private func probeHeadReachable(_ urlStr: String) async -> Bool {
        guard let url = URL(string: urlStr) else { return false }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.httpMethod = "HEAD"
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return (200..<400).contains(http.statusCode)
            }
            return false
        } catch {
            return false
        }
    }

    // MARK: - 汽水 & JOOX 自建中转接口

    private func fetchMolanQishui(id: String, quality: AudioQuality) async throws -> String {
        let codeMap: [AudioQuality: String] = [
            .k128: "Q08", .k320: "Q06", .flac: "Q02", .master: "Q01",
            .hires: "Q04", .flac24bit: "Q04", .atmos: "spatial", .atmosPlus: "spatial"
        ]
        guard let qCode = codeMap[quality] else {
            throw ResolverError.unsupportedQuality("不支持 \(quality.shortBadge)")
        }
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
        let (_, json) = try await requestJSON(
            urlString: "http://molan.guoyue2010.cn/qishui2.php?id=\(enc)&quality=\(qCode)",
            headers: ["key": "molan", "Accept": "application/json"],
            timeout: 12
        )
        let code = (json["code"] as? Int) ?? -1
        guard code == 0, let data = json["data"] as? [String: Any], let url = data["url"] as? String, url.lowercased().hasPrefix("http") else {
            throw ResolverError.invalidResponse((json["msg"] as? String) ?? "无数据")
        }
        if (data["encrypted"] as? Bool) == true || (data["playable"] as? Bool) == false {
            throw ResolverError.invalidResponse("加密流转代理源")
        }
        return url
    }

    private func fetchMolanJoox(mid: String, quality: AudioQuality) async throws -> String {
        let enc = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        let q = (quality == .flac24bit) ? "hires" : quality.rawValue
        let (_, json) = try await requestJSON(
            urlString: "http://molan.guoyue2010.cn/joox_express.php?quality=\(q)&mid=\(enc)",
            headers: ["X-API-key": "molan"],
            timeout: 12
        )
        let servers = (json["servers"] as? [String]) ?? []
        if let items = json["items"] as? [[String: Any]] {
            for item in items {
                if let urls = item["urls"] as? [String], let first = urls.first(where: { $0.lowercased().hasPrefix("http") }) {
                    return first
                }
                if let filename = item["filename"] as? String, !filename.isEmpty,
                   let vkey = item["vkey"] as? String, !vkey.isEmpty,
                   let srv = servers.first(where: { $0.lowercased().hasPrefix("http") }) {
                    return "\(srv.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/\(filename)?vkey=\(vkey)"
                }
            }
        }
        throw ResolverError.invalidResponse((json["error"] as? String) ?? "未返回播放链接")
    }
}
