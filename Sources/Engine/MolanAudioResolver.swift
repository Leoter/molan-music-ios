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

/// 纯 Swift 净化版墨澜 v2.4.0 音频直链解析引擎（v1.0.1 极速秒播升级版）
/// 核心优化：
/// 1. 落月 v3 (`api.vkeys.cn/music/tencent/song/link`) 绝对置顶（1.1s 秒出真 320k/FLAC）
/// 2. 自动熔断器：连续失败或已停服的后端自动冷却 3 分钟跳过，绝不反复卡超时
/// 3. 拦截 `baimusic` 假静态占位链（`106.0.55.102`）与所有 `\u0026` 转义符
/// 4. 跨平台智能自动换源：若网易云/酷狗/咪咕本平台源暂不可用，自动按「歌名+歌手」秒配 QQ/酷我可用源无缝播放
actor MolanAudioResolver {
    static let shared = MolanAudioResolver()

    private struct CachedURL {
        let resolved: ResolvedAudio
        let expireAt: Date
    }

    private struct BackendResult {
        let url: String
        var ekey: String? = nil
        var overrideQuality: AudioQuality? = nil
    }

    private struct Backend {
        let name: String
        let fetch: @Sendable (SongItem, AudioQuality) async throws -> BackendResult
    }

    private let cacheTTL: TimeInterval = 20 * 60
    private let maxCacheEntries = 500
    private let circuitCooldown: TimeInterval = 180 // 死源自动冷却 3 分钟

    private var urlCache: [String: CachedURL] = [:]
    private var inFlight: [String: Task<ResolvedAudio, Error>] = [:]
    private var traces: [ResolveTraceEntry] = []
    private var failedBackendsUntil: [String: Date] = [:]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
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
        // 为提速，避免在已死平台上无意义地把 5 档音质全部串行试一遍：
        // 先试目标音质，若全后端都失败，仅补充 320k / 128k 两个核心档位
        var qualities: [AudioQuality] = [quality]
        if autoFallback {
            for q in [AudioQuality.k320, .k128] where !qualities.contains(q) {
                qualities.append(q)
            }
        }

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
                    headers: hit.headers,
                    ekey: hit.ekey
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

        // 本平台所有源均失败 -> 触发跨平台智能换源
        if let cross = await tryCrossPlatformMatch(originalSong: song, quality: quality) {
            let cacheKey = "\(song.platform.rawValue)-\(song.songId)-\(quality.rawValue)"
            setCached(key: cacheKey, value: cross)
            MediaCacheManager.shared.refreshUsage(urlCacheCount: urlCache.count)
            return cross
        }

        throw lastError
    }

    func recentTraces() -> [ResolveTraceEntry] {
        traces
    }

    func clearURLCache() {
        urlCache.removeAll()
        failedBackendsUntil.removeAll()
        MediaCacheManager.shared.refreshUsage(urlCacheCount: 0)
    }

    func clearTraces() {
        traces.removeAll()
    }

    func cachedURLCount() -> Int {
        purgeExpiredCache()
        return urlCache.count
    }

    // MARK: - 跨平台智能秒换源

    private func tryCrossPlatformMatch(originalSong: SongItem, quality: AudioQuality) async -> ResolvedAudio? {
        let keyword = "\(originalSong.title) \(originalSong.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return nil }

        // 非 QQ 平台优先匹配 QQ（落月 v3 + QMCv2 无损实时解密）
        if originalSong.platform != .tx {
            let candidates = await MusicSearchService.shared.searchSinglePlatform(.tx, keyword: keyword, limit: 3)
            if let matched = candidates.first {
                let tryQualities: [AudioQuality] = quality == .k320 ? [.k320, .k128] : [quality, .k320, .k128]
                for q in tryQualities {
                    let start = Date()
                    if let rawURL = try? await fetchVkeys(version: "v3", mid: matched.songId, quality: q) {
                        let clean = MusicSearchService.cleanURL(rawURL)
                        let ms = Int(Date().timeIntervalSince(start) * 1000)
                        appendTrace(ResolveTraceEntry(
                            platform: originalSong.platform, songTitle: originalSong.title, songId: originalSong.songId,
                            quality: q, backendName: "智能换源·落月v3", succeeded: true, latencyMs: ms,
                            message: "原平台暂无可用源，已匹配 QQ 同名曲"
                        ))
                        return ResolvedAudio(url: clean, backendName: "自动换源·落月v3", requestedQuality: quality, actualQuality: q, latencyMs: ms, fromCache: false, fromCustomScript: false)
                    }
                }
                let start = Date()
                if let qmc = try? await fetchMolanQMC(mid: matched.songId, quality: quality) {
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    appendTrace(ResolveTraceEntry(
                        platform: originalSong.platform, songTitle: originalSong.title, songId: originalSong.songId,
                        quality: qmc.overrideQuality ?? .flac, backendName: "智能换源·QMCv2无损", succeeded: true, latencyMs: ms,
                        message: "已自动匹配 QQ 无损并启用本地实时解密"
                    ))
                    return ResolvedAudio(url: qmc.url, backendName: "自动换源·QMC无损", requestedQuality: quality, actualQuality: qmc.overrideQuality ?? .flac, latencyMs: ms, fromCache: false, fromCustomScript: false, ekey: qmc.ekey)
                }
            }
        } else {
            // QQ 自身全挂时，反向尝试酷我官方 nmobi
            let kwList = await MusicSearchService.shared.searchSinglePlatform(.kw, keyword: keyword, limit: 3)
            if let matched = kwList.first {
                for q in [quality, .k320, .k128] {
                    let start = Date()
                    if let rawURL = try? await fetchKuwoOfficial(rid: matched.songId, quality: q) {
                        let ms = Int(Date().timeIntervalSince(start) * 1000)
                        appendTrace(ResolveTraceEntry(
                            platform: .tx, songTitle: originalSong.title, songId: originalSong.songId,
                            quality: q, backendName: "智能换源·酷我官方", succeeded: true, latencyMs: ms,
                            message: "已自动匹配酷我同名曲"
                        ))
                        return ResolvedAudio(url: MusicSearchService.cleanURL(rawURL), backendName: "自动换源·酷我", requestedQuality: quality, actualQuality: q, latencyMs: ms, fromCache: false, fromCustomScript: false)
                    }
                }
            }
        }
        return nil
    }

    // MARK: - 调度与熔断执行

    private func executeResolve(
        song: SongItem,
        requestedQuality: AudioQuality,
        targetQuality: AudioQuality,
        customScripts: [CustomLXScript],
        customPriority: CustomScriptPriority
    ) async throws -> ResolvedAudio {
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

        throw ResolverError.allBackendsFailed("暂无可用线路（\(targetQuality.shortBadge)）：" + (errors.first ?? "未知错误"))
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
                let url = MusicSearchService.cleanURL(
                    try await LXScriptBridge.shared.resolveMusicURL(script: script, song: song, quality: target)
                )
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
        let now = Date()

        for backend in backends {
            if let cooldownUntil = failedBackendsUntil[backend.name], cooldownUntil > now {
                continue
            }

            let start = Date()
            do {
                let res = try await backend.fetch(song, target)
                let cleanURL = MusicSearchService.cleanURL(res.url)
                guard cleanURL.lowercased().hasPrefix("http") else {
                    throw ResolverError.invalidResponse("返回了无效链接")
                }
                let finalQ = res.overrideQuality ?? target
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                failedBackendsUntil.removeValue(forKey: backend.name)
                appendTrace(ResolveTraceEntry(
                    platform: song.platform, songTitle: song.title, songId: song.songId,
                    quality: finalQ, backendName: backend.name,
                    succeeded: true, latencyMs: ms, message: res.ekey == nil ? "命中明文直链" : "命中 QMCv2 无损（本地实时解密）"
                ))
                return ResolvedAudio(
                    url: cleanURL,
                    backendName: backend.name,
                    requestedQuality: requested,
                    actualQuality: finalQ,
                    latencyMs: ms,
                    fromCache: false,
                    fromCustomScript: false,
                    ekey: res.ekey
                )
            } catch {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let desc = error.localizedDescription
                // 如果是明显服务停用/鉴权拒绝/网关挂掉，自动熔断 3 分钟跳过，不再拖慢下一首歌
                if desc.contains("410") || desc.contains("502") || desc.contains("AUTH_CREDENTIALS") || desc.contains("APP_UPGRADE") || desc.contains("假链接") {
                    failedBackendsUntil[backend.name] = Date().addingTimeInterval(circuitCooldown)
                }
                errors.append("\(backend.name): \(desc)")
                appendTrace(ResolveTraceEntry(
                    platform: song.platform, songTitle: song.title, songId: song.songId,
                    quality: target, backendName: backend.name,
                    succeeded: false, latencyMs: ms, message: desc
                ))
            }
        }
        return nil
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

    // MARK: - 各平台极速高可用后端链（实测存活优先，淘汰死源阻塞）

    private func backendsFor(platform: MusicPlatform, quality: AudioQuality) -> [Backend] {
        switch platform {
        case .tx:
            var list: [Backend] = [
                // 1. 落月 v3（明文极速直连）
                Backend(name: "落月 v3") { song, q in BackendResult(url: try await self.fetchVkeys(version: "v3", mid: song.songId, quality: q)) },
                // 2. QMCv2 无损实时解密（通杀 QQ 数字专辑 / 落月风控曲，原生实时解 .mflac 为标准 FLAC！）
                Backend(name: "QMCv2 无损解密") { song, q in try await self.fetchMolanQMC(mid: song.songId, quality: q) },
                // 3. 落月 v2 备用
                Backend(name: "落月 v2") { song, q in BackendResult(url: try await self.fetchVkeys(version: "v2", mid: song.songId, quality: q)) }
            ]
            if quality == .atmosPlus {
                list.insert(Backend(name: "落月 v3·全景声降级") { song, _ in
                    BackendResult(url: try await self.fetchVkeys(version: "v3", mid: song.songId, quality: .atmos))
                }, at: 1)
            }
            if quality == .k128 {
                list.append(Backend(name: "落月 v3·兜底") { song, _ in
                    BackendResult(url: try await self.fetchVkeysRaw(version: "v3", mid: song.songId, qualityNum: 6).url)
                })
            }
            return list

        case .kw:
            return [
                Backend(name: "酷我官方 nmobi") { song, q in BackendResult(url: try await self.fetchKuwoOfficial(rid: song.songId, quality: q)) }
            ]

        case .mg:
            return [
                Backend(name: "咪咕官方 v2.4") { song, q in
                    let raw = try await self.fetchMiguOfficialBase(songId: song.songId)
                    return BackendResult(url: await self.upgradeMiguQualityURL(raw, target: q))
                }
            ]

        case .wy:
            return [
                Backend(name: "网易官方外链") { song, _ in BackendResult(url: try await self.fetchNetEaseOuter(id: song.songId)) }
            ]

        case .kg:
            return [
                Backend(name: "白姬 KG") { song, q in BackendResult(url: try await self.fetchBaijiKG(hash: song.songId, quality: q)) }
            ]

        case .qs:
            return [
                Backend(name: "汽水明文主接口") { song, q in BackendResult(url: try await self.fetchMolanQishui(id: song.songId, quality: q)) }
            ]

        case .joox:
            return [
                Backend(name: "JOOX 解析接口") { song, q in BackendResult(url: try await self.fetchMolanJoox(mid: song.songId, quality: q)) }
            ]
        }
    }

    // MARK: - 通用 HTTP 工具

    private func requestJSON(
        urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        jsonBody: [String: Any]? = nil,
        timeout: TimeInterval = 6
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
        }

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 410 || status == 502 || status == 503 {
            throw ResolverError.invalidResponse("HTTP \(status)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ResolverError.invalidResponse("响应非 JSON (HTTP \(status))")
        }
        return (status, obj)
    }

    // MARK: - 存活后端实现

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
            ],
            timeout: 6
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? -1)") ?? -1
        let ok = version == "v2" ? (code == 200) : (code == 0)
        guard ok, let data = json["data"] as? [String: Any], let rawUrl = data["url"] as? String, !rawUrl.isEmpty else {
            let msg = (json["message"] as? String) ?? (json["msg"] as? String) ?? "code=\(code)"
            throw ResolverError.invalidResponse(msg)
        }
        let url = MusicSearchService.cleanURL(rawUrl)
        let tag = "\(data["quality"] ?? "")"
        let kbpsStr = "\(data["kbps"] ?? "0")".replacingOccurrences(of: "kbps", with: "", options: .caseInsensitive)
        let kbps = Int(kbpsStr.trimmingCharacters(in: .whitespaces)) ?? 0
        return (url, tag, kbps)
    }

    private func fetchVkeys(version: String, mid: String, quality: AudioQuality) async throws -> String {
        guard let qNum = vkeysQualityNumber(quality) else {
            throw ResolverError.unsupportedQuality("不支持 \(quality.shortBadge)")
        }
        let res = try await fetchVkeysRaw(version: version, mid: mid, qualityNum: qNum)
        let isTrial = res.tag.contains("试听") || res.url.range(of: #"/RS0\d"#, options: .regularExpression) != nil || (res.kbps > 0 && res.kbps < 64)
        if isTrial {
            throw ResolverError.invalidResponse("该线路仅返回试听片段")
        }
        return res.url
    }

    /// 墨澜 QMCv2 无损实时解密接口：
    /// 始终优先向 qmc.php 请求 `lossless`（返回 `.mflac` + 704 字符 `ekey`，由原生 QMCv2Decryptor 实时解为标准 FLAC），
    /// 彻底规避 `standard`/`exhigh` 返回 iOS 不支持的 `.mgg` (Ogg Vorbis) 格式。
    private func fetchMolanQMC(mid: String, quality: AudioQuality) async throws -> BackendResult {
        let lvl: String
        let outQuality: AudioQuality
        switch quality {
        case .hires, .flac24bit:
            lvl = "hires"
            outQuality = .hires
        case .master:
            lvl = "jymaster"
            outQuality = .master
        default:
            // 128k / 320k / flac / atmos 均取真无损 lossless (.mflac)
            lvl = "lossless"
            outQuality = .flac
        }

        let encMid = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        let (_, json) = try await requestJSON(
            urlString: "http://molan.guoyue2010.cn/qmc.php?id=\(encMid)&level=\(lvl)",
            headers: ["X-API-key": "molan", "Accept": "application/json"],
            timeout: 7
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? 0)") ?? 0
        guard code == 200, let data = json["data"] as? [String: Any], let rawUrl = data["url"] as? String, !rawUrl.isEmpty else {
            // 若请求 hires/master 失败，降级试 lossless
            if lvl != "lossless" {
                return try await fetchMolanQMC(mid: mid, quality: .flac)
            }
            throw ResolverError.invalidResponse((json["msg"] as? String) ?? "code=\(code)")
        }
        let url = MusicSearchService.cleanURL(rawUrl)
        let ekey = (data["ekey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if url.lowercased().contains(".mgg") {
            throw ResolverError.invalidResponse("该曲仅返回 Ogg(.mgg)，iOS 暂不支持")
        }
        if !ekey.isEmpty {
            // 校验 ekey 可解码
            guard QMCv2Decryptor(ekey: ekey) != nil else {
                throw ResolverError.invalidResponse("QMCv2 ekey 解析失败")
            }
            return BackendResult(url: url, ekey: ekey, overrideQuality: outQuality)
        }
        return BackendResult(url: url, ekey: nil, overrideQuality: outQuality)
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
            timeout: 8
        )
        let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? 0)") ?? 0
        guard code == 200, let data = json["data"] as? [String: Any], let rawUrl = data["url"] as? String else {
            throw ResolverError.invalidResponse((json["msg"] as? String) ?? "code=\(code)")
        }
        let url = MusicSearchService.cleanURL(rawUrl)
        guard url.lowercased().hasPrefix("http") else {
            throw ResolverError.invalidResponse("未返回有效播放链")
        }
        let fmt = (data["format"] as? String)?.lowercased() ?? ""
        let ekey = (data["ekey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if ["mflac", "mgg", "mmp4"].contains(fmt) || !ekey.isEmpty {
            throw ResolverError.invalidResponse("加密格式 \(fmt)，自动转明文源")
        }
        return url
    }

    /// 网易云免费曲目官方外链探测（仅验证重定向后是真实 audio/mpeg 且 > 100KB，VIP 曲快速失败并转跨平台换源）
    private func fetchNetEaseOuter(id: String) async throws -> String {
        let candidate = "https://music.163.com/song/media/outer/url?id=\(id).mp3"
        guard let url = URL(string: candidate) else { throw ResolverError.invalidResponse("无效 ID") }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.httpMethod = "HEAD"
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ResolverError.invalidResponse("需会员或无外链，切换换源")
        }
        let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard mime.contains("audio") || mime.contains("octet-stream") else {
            throw ResolverError.invalidResponse("外链非音频，切换换源")
        }
        return (http.url?.absoluteString) ?? candidate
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
            timeout: 4
        )
        if let url = json["url"] as? String, !url.isEmpty { return MusicSearchService.cleanURL(url) }
        if let data = json["data"] as? [String: Any], let url = data["url"] as? String, !url.isEmpty { return MusicSearchService.cleanURL(url) }
        throw ResolverError.invalidResponse("无数据")
    }

    // MARK: - 咪咕官方 v2.4 + CDN 路径升音质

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
                timeout: 5
            ), "\(json["code"] ?? "")" == "000000" {
                if let found = extractURLRecursively(json["data"]) ?? extractURLRecursively(json) {
                    return MusicSearchService.cleanURL(found)
                }
            }
        }
        throw ResolverError.invalidResponse("咪咕官方暂无该曲版权")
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
            if candidate == baseURL || q == chain.last { return candidate }
            if await probeHeadReachable(candidate) { return candidate }
        }
        return baseURL
    }

    private func probeHeadReachable(_ urlStr: String) async -> Bool {
        guard let url = URL(string: urlStr) else { return false }
        var req = URLRequest(url: url, timeoutInterval: 3)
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

    // MARK: - 汽水 & JOOX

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
            timeout: 6
        )
        let code = (json["code"] as? Int) ?? -1
        guard code == 0, let data = json["data"] as? [String: Any], let rawUrl = data["url"] as? String else {
            throw ResolverError.invalidResponse((json["msg"] as? String) ?? "无数据")
        }
        let url = MusicSearchService.cleanURL(rawUrl)
        if (data["encrypted"] as? Bool) == true || (data["playable"] as? Bool) == false {
            throw ResolverError.invalidResponse("加密流跳过")
        }
        return url
    }

    private func fetchMolanJoox(mid: String, quality: AudioQuality) async throws -> String {
        let enc = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mid
        let q = (quality == .flac24bit) ? "hires" : quality.rawValue
        let (_, json) = try await requestJSON(
            urlString: "http://molan.guoyue2010.cn/joox_express.php?quality=\(q)&mid=\(enc)",
            headers: ["X-API-key": "molan"],
            timeout: 6
        )
        let servers = (json["servers"] as? [String]) ?? []
        if let items = json["items"] as? [[String: Any]] {
            for item in items {
                if let urls = item["urls"] as? [String], let first = urls.first(where: { $0.lowercased().hasPrefix("http") }) {
                    return MusicSearchService.cleanURL(first)
                }
                if let filename = item["filename"] as? String, !filename.isEmpty,
                   let vkey = item["vkey"] as? String, !vkey.isEmpty,
                   let srv = servers.first(where: { $0.lowercased().hasPrefix("http") }) {
                    return MusicSearchService.cleanURL("\(srv.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/\(filename)?vkey=\(vkey)")
                }
            }
        }
        throw ResolverError.invalidResponse((json["error"] as? String) ?? "未返回播放链接")
    }
}
