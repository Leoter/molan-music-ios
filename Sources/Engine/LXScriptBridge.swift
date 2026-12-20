import Foundation
import JavaScriptCore

enum LXBridgeError: LocalizedError {
    case contextInitFailed
    case scriptEvalFailed(String)
    case noRequestHandler
    case timeout
    case unsupportedResponse(String)

    var errorDescription: String? {
        switch self {
        case .contextInitFailed: return "JS 引擎初始化失败"
        case .scriptEvalFailed(let m): return "脚本加载失败：\(m)"
        case .noRequestHandler: return "脚本未注册 lx.on('request') 处理函数"
        case .timeout: return "自定义脚本解析超时"
        case .unsupportedResponse(let m): return m
        }
    }
}

/// 基于 iOS 原生 `JavaScriptCore` 的洛雪音乐（LX Music）自定义 JS 音源热扩展运行时
/// - 完整兼容 `globalThis.lx` 事件协议：`EVENT_NAMES` / `on` / `send` / `request` / `currentScriptInfo` / `env` / `utils.buffer`
/// - 支持随时从文件、URL 或剪贴板导入新版洛雪音源脚本，无惧上游接口变动
final class LXScriptBridge {
    static let shared = LXScriptBridge()

    private let jsQueue = DispatchQueue(label: "com.leoter.molan.lxbridge")
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 18
        return URLSession(configuration: cfg)
    }()

    private var cachedScriptId: UUID?
    private var cachedScriptHash: Int?
    private var context: JSContext?
    private var requestHandler: JSValue?
    private var consoleLogs: [String] = []
    private var timers: [Int: DispatchWorkItem] = [:]
    private var nextTimerId = 1

    private init() {}

    /// 从洛雪脚本头部 /*! ... */ 注释中自动提取名称、版本、作者、简介
    static func parseHeaderMetadata(from raw: String, fallbackName: String = "自定义音源") -> (name: String, version: String, author: String, description: String) {
        func extract(_ tag: String) -> String? {
            let pattern = #"@\#(tag)\s+([^\r\n]+)"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                  let range = Range(match.range(at: 1), in: raw) else {
                return nil
            }
            return String(raw[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (
            name: extract("name") ?? fallbackName,
            version: extract("version") ?? "1.0.0",
            author: extract("author") ?? "自定义脚本",
            description: extract("description") ?? "兼容 LX Music 自定义音源脚本"
        )
    }

    func recentLogs() -> [String] {
        jsQueue.sync { consoleLogs }
    }

    func resetRuntime() {
        jsQueue.async { [weak self] in
            self?.teardownLocked()
        }
    }

    /// 预热校验脚本是否可正常注册
    func validateScript(_ script: CustomLXScript) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            jsQueue.async { [weak self] in
                guard let self else { cont.resume(throwing: LXBridgeError.contextInitFailed); return }
                do {
                    try self.ensureLoadedLocked(script: script)
                    let summary = self.consoleLogs.suffix(3).joined(separator: "\n")
                    cont.resume(returning: summary.isEmpty ? "脚本加载成功，已注册请求处理函数" : summary)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// 调用自定义洛雪 JS 音源脚本解析音频 URL
    func resolveMusicURL(script: CustomLXScript, song: SongItem, quality: AudioQuality) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            jsQueue.async { [weak self] in
                guard let self else { cont.resume(throwing: LXBridgeError.contextInitFailed); return }
                do {
                    try self.ensureLoadedLocked(script: script)
                    guard let ctx = self.context, let handler = self.requestHandler else {
                        throw LXBridgeError.noRequestHandler
                    }

                    var finished = false
                    let finishOnce: (Result<String, Error>) -> Void = { result in
                        guard !finished else { return }
                        finished = true
                        cont.resume(with: result)
                    }

                    let timeoutWork = DispatchWorkItem {
                        finishOnce(.failure(LXBridgeError.timeout))
                    }
                    self.jsQueue.asyncAfter(deadline: .now() + 16, execute: timeoutWork)

                    let musicInfo: [String: Any] = [
                        "id": song.songId,
                        "songmid": song.songId,
                        "rid": song.songId,
                        "hash": song.songId,
                        "name": song.title,
                        "singer": song.artist,
                        "albumName": song.album,
                        "albumId": song.albumId ?? "",
                        "interval": song.formattedDuration
                    ]
                    let payload: [String: Any] = [
                        "action": "musicUrl",
                        "source": song.platform.rawValue,
                        "info": [
                            "type": quality.rawValue,
                            "musicInfo": musicInfo
                        ]
                    ]

                    let onResolve: @convention(block) (JSValue) -> Void = { val in
                        timeoutWork.cancel()
                        if val.isString, let str = val.toString(), str.lowercased().hasPrefix("http") {
                            finishOnce(.success(str))
                            return
                        }
                        if val.isObject, let dict = val.toDictionary() as? [String: Any] {
                            if let ekey = dict["ekey"] as? String, !ekey.isEmpty {
                                finishOnce(.failure(LXBridgeError.unsupportedResponse("脚本返回加密流（含 ekey），标准播放器暂不支持")))
                                return
                            }
                            if let spade = dict["spade_a"] as? String, !spade.isEmpty {
                                finishOnce(.failure(LXBridgeError.unsupportedResponse("脚本返回加密流（含 spade_a），标准播放器暂不支持")))
                                return
                            }
                            if let url = dict["url"] as? String, url.lowercased().hasPrefix("http") {
                                finishOnce(.success(url))
                                return
                            }
                        }
                        finishOnce(.failure(LXBridgeError.unsupportedResponse("脚本未返回有效 HTTP 链接")))
                    }

                    let onReject: @convention(block) (JSValue) -> Void = { err in
                        timeoutWork.cancel()
                        let msg = err.toString() ?? "脚本返回拒绝"
                        finishOnce(.failure(LXBridgeError.unsupportedResponse(msg)))
                    }

                    ctx.setObject(handler, forKeyedSubscript: "__molan_handler" as NSString)
                    ctx.setObject(payload, forKeyedSubscript: "__molan_payload" as NSString)
                    ctx.setObject(onResolve, forKeyedSubscript: "__molan_ok" as NSString)
                    ctx.setObject(onReject, forKeyedSubscript: "__molan_fail" as NSString)

                    ctx.evaluateScript("""
                    (function() {
                      try {
                        Promise.resolve(__molan_handler(__molan_payload))
                          .then(function(res) { __molan_ok(res); })
                          .catch(function(err) { __molan_fail((err && err.message) ? err.message : String(err)); });
                      } catch (e) {
                        __molan_fail((e && e.message) ? e.message : String(e));
                      }
                    })();
                    """)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - 内部运行时构建

    private func teardownLocked() {
        for item in timers.values { item.cancel() }
        timers.removeAll()
        requestHandler = nil
        context = nil
        cachedScriptId = nil
        cachedScriptHash = nil
    }

    private func ensureLoadedLocked(script: CustomLXScript) throws {
        let hash = script.rawScript.hashValue
        if cachedScriptId == script.id, cachedScriptHash == hash, context != nil, requestHandler != nil {
            return
        }
        teardownLocked()
        consoleLogs.removeAll()

        guard let ctx = JSContext() else {
            throw LXBridgeError.contextInitFailed
        }

        var evalError: String?
        ctx.exceptionHandler = { [weak self] _, exception in
            let msg = exception?.toString() ?? "Unknown JS Exception"
            evalError = msg
            self?.appendLogLocked("[ERROR] \(msg)")
        }

        installPolyfillsLocked(in: ctx, rawScript: script.rawScript)
        ctx.evaluateScript(script.rawScript)

        if let evalError {
            teardownLocked()
            throw LXBridgeError.scriptEvalFailed(evalError)
        }
        guard requestHandler != nil else {
            teardownLocked()
            throw LXBridgeError.noRequestHandler
        }

        context = ctx
        cachedScriptId = script.id
        cachedScriptHash = hash
    }

    private func installPolyfillsLocked(in ctx: JSContext, rawScript: String) {
        // console.log / warn / error
        let logBlock: @convention(block) (JSValue) -> Void = { [weak self] msg in
            self?.appendLogLocked(msg.toString() ?? "")
        }
        ctx.setObject(logBlock, forKeyedSubscript: "__nativeLog" as NSString)

        // setTimeout / clearTimeout
        let setTimeoutBlock: @convention(block) (JSValue, Double) -> Int = { [weak self] cb, ms in
            guard let self else { return 0 }
            let id = self.nextTimerId
            self.nextTimerId += 1
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.timers.removeValue(forKey: id)
                cb.call(withArguments: [])
            }
            self.timers[id] = work
            self.jsQueue.asyncAfter(deadline: .now() + max(0.001, ms / 1000.0), execute: work)
            return id
        }
        let clearTimeoutBlock: @convention(block) (Int) -> Void = { [weak self] id in
            self?.timers.removeValue(forKey: id)?.cancel()
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)

        // lx.on
        let lxOn: @convention(block) (String, JSValue) -> Void = { [weak self] eventName, handler in
            if eventName == "request" {
                self?.requestHandler = handler
            }
        }
        let lxSend: @convention(block) (String, JSValue) -> Void = { [weak self] eventName, _ in
            self?.appendLogLocked("[lx.send] \(eventName)")
        }

        // lx.request(url, options, callback)
        let lxRequest: @convention(block) (String, JSValue, JSValue) -> Void = { [weak self] urlStr, optionsVal, callback in
            guard let self else { return }
            guard let url = URL(string: urlStr) else {
                callback.call(withArguments: ["Invalid URL", NSNull()])
                return
            }
            let opts = (optionsVal.toDictionary() as? [String: Any]) ?? [:]
            let method = (opts["method"] as? String)?.uppercased() ?? "GET"
            let timeoutMs = (opts["timeout"] as? Double) ?? 12000
            var req = URLRequest(url: url, timeoutInterval: max(3, timeoutMs / 1000.0))
            req.httpMethod = method

            if let headers = opts["headers"] as? [String: Any] {
                for (k, v) in headers {
                    req.setValue("\(v)", forHTTPHeaderField: k)
                }
            }
            if let bodyObj = opts["body"] {
                if let bodyStr = bodyObj as? String {
                    req.httpBody = Data(bodyStr.utf8)
                } else if JSONSerialization.isValidJSONObject(bodyObj),
                          let data = try? JSONSerialization.data(withJSONObject: bodyObj) {
                    req.httpBody = data
                    if req.value(forHTTPHeaderField: "Content-Type") == nil {
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                }
            }

            let task = self.session.dataTask(with: req) { [weak self] data, resp, err in
                guard let self else { return }
                self.jsQueue.async {
                    if let err {
                        callback.call(withArguments: [err.localizedDescription, NSNull()])
                        return
                    }
                    let http = resp as? HTTPURLResponse
                    let statusCode = http?.statusCode ?? 0
                    var respHeaders: [String: String] = [:]
                    if let all = http?.allHeaderFields {
                        for (k, v) in all {
                            respHeaders["\(k)".lowercased()] = "\(v)"
                        }
                    }
                    let bodyText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    var parsedBody: Any = bodyText
                    if let data, let json = try? JSONSerialization.jsonObject(with: data) {
                        parsedBody = json
                    }
                    let respObj: [String: Any] = [
                        "statusCode": statusCode,
                        "headers": respHeaders,
                        "body": parsedBody
                    ]
                    callback.call(withArguments: [NSNull(), respObj])
                }
            }
            task.resume()
        }

        ctx.setObject(lxOn, forKeyedSubscript: "__lxOn" as NSString)
        ctx.setObject(lxSend, forKeyedSubscript: "__lxSend" as NSString)
        ctx.setObject(lxRequest, forKeyedSubscript: "__lxRequest" as NSString)
        ctx.setObject(rawScript, forKeyedSubscript: "__lxRawScript" as NSString)

        ctx.evaluateScript("""
        var globalThis = this;
        var console = {
          log: function() { __nativeLog(Array.prototype.slice.call(arguments).map(String).join(' ')); },
          warn: function() { __nativeLog('[WARN] ' + Array.prototype.slice.call(arguments).map(String).join(' ')); },
          error: function() { __nativeLog('[ERR] ' + Array.prototype.slice.call(arguments).map(String).join(' ')); }
        };
        globalThis.lx = {
          EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
          env: { platform: 'ios' },
          version: '2.0.0',
          currentScriptInfo: { rawScript: __lxRawScript },
          utils: {
            buffer: {
              bufToString: function(buf) { return typeof buf === 'string' ? buf : String(buf); },
              from: function(s) { return String(s); }
            }
          },
          on: __lxOn,
          send: __lxSend,
          request: __lxRequest
        };
        """)
    }

    private func appendLogLocked(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        consoleLogs.append(trimmed)
        if consoleLogs.count > 80 {
            consoleLogs.removeFirst(consoleLogs.count - 80)
        }
    }
}
