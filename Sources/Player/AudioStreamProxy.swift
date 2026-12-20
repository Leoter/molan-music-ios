import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// 播放阶段实时诊断日志中心（与解析日志分离，支持设置页一键查看与复制）
@MainActor
final class PlaybackLogStore: ObservableObject {
    static let shared = PlaybackLogStore()

    @Published private(set) var lines: [String] = []
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    func log(_ message: String) {
        let entry = "[\(formatter.string(from: Date()))] \(message)"
        lines.insert(entry, at: 0)
        if lines.count > 160 {
            lines.removeLast(lines.count - 160)
        }
    }

    func clear() {
        lines.removeAll()
    }

    var fullText: String {
        lines.reversed().joined(separator: "\n")
    }
}

/// 基于 `AVAssetResourceLoaderDelegate` 的高性能流式音频代理与 MIME 纠偏器
///
/// 解决的核心痛点：
/// QQ 音乐 CDN 对真无损 FLAC (`F000...flac`) 会返回错误的 `Content-Type: audio/x-ogg`，
/// 导致 iOS 原生 `AVPlayer` 直接拒播或永久加载。
/// 本代理拦截 `molan-http://` / `molan-https://`，透传精准 HTTP Range 流，并根据真实文件魔数
/// (`fLaC` / `ID3` / `ftyp` / `RIFF`) 与扩展名自动修正为正确的 iOS UTI，实现 55MB 真无损 FLAC 秒开拖动播放。
final class AudioStreamProxy: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate {
    private static let customHTTPScheme = "molan-http"
    private static let customHTTPSScheme = "molan-https"

    private final class PendingTask {
        let loadingRequest: AVAssetResourceLoadingRequest
        let originalURL: URL
        var dataTask: URLSessionDataTask?
        var expectedStartOffset: Int64
        var currentStreamOffset: Int64
        var maxRespondBytes: Int64?
        var respondedBytes: Int64 = 0
        var skippedBytes: Int64 = 0
        var serverReturnedFullFile = false
        var contentInfoFilled = false
        var detectedTotalLength: Int64 = 0
        var rawContentType: String = ""
        var loggedStart = false

        init(loadingRequest: AVAssetResourceLoadingRequest, originalURL: URL, offset: Int64, maxRespond: Int64?) {
            self.loadingRequest = loadingRequest
            self.originalURL = originalURL
            self.expectedStartOffset = offset
            self.currentStreamOffset = offset
            self.maxRespondBytes = maxRespond
        }
    }

    private let loaderQueue = DispatchQueue(label: "com.leoter.molan.streamproxy")
    private var headers: [String: String]
    private let decryptor: QMCv2Decryptor?
    private var pendingByTaskID: [Int: PendingTask] = [:]
    private var taskByLoadingRequest: [ObjectIdentifier: URLSessionDataTask] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 120
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let opQueue = OperationQueue()
        opQueue.underlyingQueue = loaderQueue
        opQueue.maxConcurrentOperationCount = 1
        return URLSession(configuration: cfg, delegate: self, delegateQueue: opQueue)
    }()

    init(headers: [String: String], ekey: String? = nil) {
        self.headers = headers
        if let ekey, !ekey.isEmpty {
            self.decryptor = QMCv2Decryptor(ekey: ekey)
        } else {
            self.decryptor = nil
        }
        super.init()
    }

    /// 将真实 http(s) URL 转为自定义 scheme 并绑定当前代理，返回可直接播放的 AVURLAsset
    func makeAsset(for remoteURL: URL) -> AVURLAsset {
        guard var comps = URLComponents(url: remoteURL, resolvingAgainstBaseURL: false) else {
            return AVURLAsset(url: remoteURL)
        }
        if comps.scheme?.lowercased() == "https" {
            comps.scheme = Self.customHTTPSScheme
        } else if comps.scheme?.lowercased() == "http" {
            comps.scheme = Self.customHTTPScheme
        } else {
            return AVURLAsset(url: remoteURL)
        }
        guard let proxyURL = comps.url else {
            return AVURLAsset(url: remoteURL)
        }
        let asset = AVURLAsset(url: proxyURL)
        asset.resourceLoader.setDelegate(self, queue: loaderQueue)
        return asset
    }

    func invalidate() {
        loaderQueue.async { [weak self] in
            guard let self else { return }
            for task in self.taskByLoadingRequest.values {
                task.cancel()
            }
            self.taskByLoadingRequest.removeAll()
            self.pendingByTaskID.removeAll()
            self.session.invalidateAndCancel()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let reqURL = loadingRequest.request.url,
              let realURL = restoreOriginalURL(from: reqURL) else {
            return false
        }

        var startOffset: Int64 = 0
        var endOffset: Int64? = nil
        var maxRespondBytes: Int64? = nil

        if let dataReq = loadingRequest.dataRequest {
            startOffset = dataReq.currentOffset > 0 ? dataReq.currentOffset : dataReq.requestedOffset
            if !dataReq.requestsAllDataToEndOfResource && dataReq.requestedLength > 0 {
                maxRespondBytes = Int64(dataReq.requestedLength)
                let minFetchEnd = (startOffset == 0 && dataReq.requestedLength < 16) ? 15 : (startOffset + Int64(dataReq.requestedLength) - 1)
                endOffset = minFetchEnd
            }
        } else if loadingRequest.contentInformationRequest != nil {
            startOffset = 0
            endOffset = 63
        }

        var urlReq = URLRequest(url: realURL, timeoutInterval: 15)
        urlReq.httpMethod = "GET"
        urlReq.setValue("AppleCoreMedia/1.0.0.21A329 (iPhone; U; CPU OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers {
            urlReq.setValue(v, forHTTPHeaderField: k)
        }
        if let endOffset {
            urlReq.setValue("bytes=\(startOffset)-\(endOffset)", forHTTPHeaderField: "Range")
        } else {
            urlReq.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range")
        }

        let pending = PendingTask(loadingRequest: loadingRequest, originalURL: realURL, offset: startOffset, maxRespond: maxRespondBytes)
        let task = session.dataTask(with: urlReq)
        pending.dataTask = task
        pendingByTaskID[task.taskIdentifier] = pending
        taskByLoadingRequest[ObjectIdentifier(loadingRequest)] = task
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(loadingRequest)
        if let task = taskByLoadingRequest.removeValue(forKey: key) {
            pendingByTaskID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let pending = pendingByTaskID[dataTask.taskIdentifier] else {
            completionHandler(.cancel)
            return
        }

        guard let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }

        guard (200..<300).contains(http.statusCode) else {
            let err = NSError(domain: "MolanStreamProxy", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "音频服务器返回 HTTP \(http.statusCode)"
            ])
            logAsync("[StreamProxy] 拒绝 HTTP \(http.statusCode) -> \(pending.originalURL.host ?? "")")
            finish(pending: pending, taskID: dataTask.taskIdentifier, error: err)
            completionHandler(.cancel)
            return
        }

        pending.rawContentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        pending.serverReturnedFullFile = (http.statusCode == 200)
        pending.detectedTotalLength = Self.parseTotalLength(from: http)

        if !pending.loggedStart && pending.expectedStartOffset == 0 {
            pending.loggedStart = true
            logAsync("[StreamProxy] HTTP \(http.statusCode) | 原始CT=\(pending.rawContentType) | 总大小=\(pending.detectedTotalLength)B")
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let pending = pendingByTaskID[dataTask.taskIdentifier] else { return }
        guard !pending.loadingRequest.isCancelled else {
            dataTask.cancel()
            pendingByTaskID.removeValue(forKey: dataTask.taskIdentifier)
            return
        }

        // 如果服务器忽略 Range 返回了 200 全文件，先跳过前面的字节对齐到 expectedStartOffset
        var chunk = data
        if pending.serverReturnedFullFile && pending.skippedBytes < pending.expectedStartOffset {
            let needSkip = pending.expectedStartOffset - pending.skippedBytes
            if Int64(chunk.count) <= needSkip {
                pending.skippedBytes += Int64(chunk.count)
                return
            } else {
                chunk = chunk.subdata(in: Int(needSkip)..<chunk.count)
                pending.skippedBytes = pending.expectedStartOffset
            }
        }

        // 若携带 QMCv2 密钥，按当前精确文件字节偏移原位解密成标准 FLAC/MP3 字节流
        let chunkOffset = pending.currentStreamOffset
        pending.currentStreamOffset += Int64(chunk.count)
        if let decryptor {
            chunk = decryptor.decrypt(chunk, atOffset: chunkOffset)
        }

        // 结合解密后的真实首包魔数 + 扩展名精准修正 UTI（彻底修复 QQ audio/x-ogg 与 .mflac）
        if !pending.contentInfoFilled {
            pending.contentInfoFilled = true
            if let infoReq = pending.loadingRequest.contentInformationRequest {
                let uti = Self.resolveAudioUTI(firstBytes: chunk, url: pending.originalURL, rawContentType: pending.rawContentType)
                infoReq.contentType = uti
                infoReq.isByteRangeAccessSupported = true
                if pending.detectedTotalLength > 0 {
                    infoReq.contentLength = pending.detectedTotalLength
                }
                if pending.expectedStartOffset == 0 {
                    let magicHex = chunk.prefix(4).map { String(format: "%02x", $0) }.joined()
                    logAsync("[StreamProxy] \(decryptor == nil ? "明文" : "QMCv2解密") 魔数=\(magicHex) -> UTI=\(uti)")
                }
            }
        }

        guard let dataReq = pending.loadingRequest.dataRequest else { return }

        if let limit = pending.maxRespondBytes {
            let remain = limit - pending.respondedBytes
            if remain <= 0 { return }
            if Int64(chunk.count) > remain {
                chunk = chunk.prefix(Int(remain))
            }
        }

        if !chunk.isEmpty {
            pending.respondedBytes += Int64(chunk.count)
            dataReq.respond(with: chunk)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let pending = pendingByTaskID[task.taskIdentifier] else { return }
        if let nsErr = error as NSError?, nsErr.code == NSURLErrorCancelled {
            cleanup(pending: pending, taskID: task.taskIdentifier)
            return
        }
        if let error {
            logAsync("[StreamProxy] 流传输错误: \(error.localizedDescription)")
        }
        finish(pending: pending, taskID: task.taskIdentifier, error: error)
    }

    // MARK: - 工具方法

    private func finish(pending: PendingTask, taskID: Int, error: Error?) {
        cleanup(pending: pending, taskID: taskID)
        guard !pending.loadingRequest.isCancelled, !pending.loadingRequest.isFinished else { return }
        if let error {
            pending.loadingRequest.finishLoading(with: error)
        } else {
            pending.loadingRequest.finishLoading()
        }
    }

    private func cleanup(pending: PendingTask, taskID: Int) {
        pendingByTaskID.removeValue(forKey: taskID)
        taskByLoadingRequest.removeValue(forKey: ObjectIdentifier(pending.loadingRequest))
    }

    private func restoreOriginalURL(from proxyURL: URL) -> URL? {
        guard var comps = URLComponents(url: proxyURL, resolvingAgainstBaseURL: false) else { return nil }
        if comps.scheme == Self.customHTTPSScheme {
            comps.scheme = "https"
        } else if comps.scheme == Self.customHTTPScheme {
            comps.scheme = "http"
        }
        return comps.url
    }

    private static func parseTotalLength(from http: HTTPURLResponse) -> Int64 {
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/") {
            let totalStr = String(range[range.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        if http.expectedContentLength > 0 {
            return http.expectedContentLength
        }
        if let cl = http.value(forHTTPHeaderField: "Content-Length"), let val = Int64(cl), val > 0 {
            return val
        }
        return 0
    }

    /// 优先用文件真实魔数识别音频格式，其次按 URL 后缀，最后兜底 HTTP Content-Type
    private static func resolveAudioUTI(firstBytes: Data, url: URL, rawContentType: String) -> String {
        let bytes = Array(firstBytes.prefix(12))
        if bytes.count >= 4 {
            // "fLaC" -> 66 4C 61 43
            if bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 {
                return "org.xiph.flac"
            }
            // "ID3" -> 49 44 33 或 MP3 帧同步头 FF FB / FF F3 / FF F2
            if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) ||
               (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
                return UTType.mp3.identifier
            }
            // "RIFF" -> WAV
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
                return UTType.wav.identifier
            }
        }
        if bytes.count >= 8 {
            // MP4 / M4A ("ftyp" at offset 4)
            if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
                return UTType.mpeg4Audio.identifier
            }
        }

        // 回退按 URL 后缀判定
        switch url.pathExtension.lowercased() {
        case "flac": return "org.xiph.flac"
        case "mp3": return UTType.mp3.identifier
        case "m4a", "mp4", "aac": return UTType.mpeg4Audio.identifier
        case "wav": return UTType.wav.identifier
        default: break
        }

        // 最后按 MIME 判定（绝不放行误导 AVPlayer 的 audio/x-ogg）
        if rawContentType.contains("flac") { return "org.xiph.flac" }
        if rawContentType.contains("mpeg") || rawContentType.contains("mp3") { return UTType.mp3.identifier }
        if rawContentType.contains("mp4") || rawContentType.contains("aac") { return UTType.mpeg4Audio.identifier }
        if rawContentType.contains("wav") { return UTType.wav.identifier }
        return UTType.mp3.identifier
    }

    private func logAsync(_ message: String) {
        Task { @MainActor in
            PlaybackLogStore.shared.log(message)
        }
    }
}
