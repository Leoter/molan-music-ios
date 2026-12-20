import SwiftUI
import UniformTypeIdentifiers

/// 仿 Apple Music / iOS 原生 InsetGrouped 设置页
/// - 置顶「智能缓存空间」卡片：直观进度条 + 最高上限一键选择 + 分类快清 + 一键清理全部缓存
/// - 完整保留音质策略、自定义洛雪 JS 音源热扩展、解析与播放诊断日志（一键复制）
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var cache: MediaCacheManager
    @EnvironmentObject private var player: AudioPlayerManager

    @State private var isCleaning = false

    private var usageRatio: Double {
        let limit = cache.maxCacheLimit.rawValue
        guard limit > 0 else { return 0 }
        return min(1.0, Double(cache.usage.totalBytes) / Double(limit))
    }

    var body: some View {
        NavigationStack {
            List {
                // 1. 置顶智能缓存管理（交互极简清晰）
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("已用缓存", systemImage: "internaldrive.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MolanPalette.ink)
                            Spacer()
                            Text("\(cache.usage.formattedTotal) / \(cache.maxCacheLimit.label)")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(MolanPalette.accent)
                        }

                        if cache.maxCacheLimit != .unlimited {
                            ProgressView(value: usageRatio, total: 1)
                                .tint(usageRatio > 0.85 ? MolanPalette.amber : MolanPalette.accent)
                        }

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("音频秒播缓存")
                                    .font(.caption2)
                                    .foregroundStyle(MolanPalette.muted)
                                Text("\(cache.usage.audioCount) 首 · \(cache.usage.formattedAudio)")
                                    .font(.caption.weight(.semibold))
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("封面与歌词")
                                    .font(.caption2)
                                    .foregroundStyle(MolanPalette.muted)
                                Text(cache.usage.formattedMeta)
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    Picker("最高缓存上限", selection: $cache.maxCacheLimit) {
                        ForEach(CacheLimitOption.allCases) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }

                    Toggle("听歌时自动缓存（重播秒开）", isOn: $cache.autoCacheWhilePlaying)
                        .tint(MolanPalette.accent)

                    Button(role: .destructive) {
                        MolanPalette.hapticMedium()
                        isCleaning = true
                        Task {
                            let freed = await cache.clearAllCaches {
                                await MolanAudioResolver.shared.clearURLCache()
                            }
                            await MainActor.run {
                                isCleaning = false
                                MolanPalette.hapticSuccess()
                                let sizeStr = ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)
                                settings.showToast("已清理全部缓存（释放 \(sizeStr)）")
                            }
                        }
                    } label: {
                        HStack {
                            Label(isCleaning ? "正在清理…" : "一键清理全部缓存", systemImage: "trash")
                            Spacer()
                            if isCleaning { ProgressView() }
                        }
                    }
                    .disabled(isCleaning)
                } header: {
                    Text("智能缓存空间")
                } footer: {
                    Text("超出上限时按 LRU 自动淘汰最久未听歌曲。清理缓存不会删除「资料库 → 已下载」中的永久离线歌曲。")
                }

                // 2. 音质与外观
                Section("音频与外观") {
                    Picker("在线播放音质", selection: $settings.playQuality) {
                        ForEach(AudioQuality.pickerChoices) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    Picker("默认下载音质", selection: $settings.downloadQuality) {
                        ForEach(AudioQuality.pickerChoices) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    Toggle("缺失高音质时自动降级", isOn: $settings.autoQualityFallback)
                        .tint(MolanPalette.accent)
                    Picker("外观模式", selection: $settings.appearance) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }

                // 3. 音源热扩展与诊断
                Section("音源与诊断") {
                    NavigationLink {
                        CustomScriptsView()
                    } label: {
                        HStack {
                            Label("自定义洛雪 JS 音源", systemImage: "doc.text.fill")
                            Spacer()
                            Text("\(settings.customScripts.filter(\.isEnabled).count) 启用")
                                .font(.caption)
                                .foregroundStyle(MolanPalette.muted)
                        }
                    }

                    NavigationLink {
                        ResolveDiagnosticsView()
                    } label: {
                        Label("解析与播放诊断日志", systemImage: "waveform.path.ecg")
                    }
                }

                // 4. 关于
                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("2.2.0 · Apple Music 风格")
                            .foregroundStyle(MolanPalette.muted)
                    }
                    HStack {
                        Text("内置引擎")
                        Spacer()
                        Text("净化墨澜 + QMCv2 无损实时解密")
                            .font(.caption)
                            .foregroundStyle(MolanPalette.muted)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: player.currentSong == nil ? 8 : 74)
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                Task {
                    let cnt = await MolanAudioResolver.shared.cachedURLCount()
                    cache.refreshUsage(urlCacheCount: cnt)
                }
            }
        }
    }
}

// MARK: - 自定义洛雪 JS 音源管理页

struct CustomScriptsView: View {
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var showImporter = false
    @State private var showPasteSheet = false
    @State private var pasteCode = ""
    @State private var urlInput = ""
    @State private var isImporting = false

    var body: some View {
        List {
            Section("调度优先级") {
                Picker("优先级", selection: $settings.customPriority) {
                    ForEach(CustomScriptPriority.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section("导入新版洛雪 .js 音源") {
                Button {
                    showImporter = true
                } label: {
                    Label("从「文件」选择 .js 脚本", systemImage: "folder")
                }

                Button {
                    showPasteSheet = true
                } label: {
                    Label("粘贴 JS 脚本代码", systemImage: "doc.on.clipboard")
                }

                HStack {
                    TextField("粘贴 .js 直链地址", text: $urlInput)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(isImporting ? "拉取中" : "拉取") {
                        importFromURL()
                    }
                    .disabled(isImporting || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("已导入脚本（\(settings.customScripts.count)）") {
                if settings.customScripts.isEmpty {
                    Text("尚未导入自定义脚本。内置净化版墨澜 + QMCv2 引擎已默认生效。")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                } else {
                    ForEach(settings.customScripts) { script in
                        Toggle(isOn: Binding(
                            get: { script.isEnabled },
                            set: { _ in settings.toggleScript(script.id) }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(script.name) v\(script.version)")
                                    .font(.subheadline.weight(.semibold))
                                Text(script.descriptionText)
                                    .font(.caption2)
                                    .foregroundStyle(MolanPalette.muted)
                                    .lineLimit(2)
                            }
                        }
                        .tint(MolanPalette.accent)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            settings.removeScript(settings.customScripts[idx].id)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("自定义洛雪音源")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.javaScript, .plainText, .sourceCode]) { result in
            guard case .success(let url) = result else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                settings.showToast("无法读取脚本文件")
                return
            }
            Task {
                do {
                    let added = try await settings.addCustomScript(rawJS: text, fallbackName: url.deletingPathExtension().lastPathComponent)
                    MolanPalette.hapticSuccess()
                    settings.showToast("已导入：\(added.name)")
                } catch {
                    settings.showToast(error.localizedDescription)
                }
            }
        }
        .sheet(isPresented: $showPasteSheet) {
            NavigationStack {
                TextEditor(text: $pasteCode)
                    .font(.system(size: 12, design: .monospaced))
                    .padding()
                    .navigationTitle("粘贴洛雪 JS 音源")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("取消") { showPasteSheet = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("校验并保存") {
                                let code = pasteCode
                                Task {
                                    do {
                                        let added = try await settings.addCustomScript(rawJS: code)
                                        showPasteSheet = false
                                        pasteCode = ""
                                        MolanPalette.hapticSuccess()
                                        settings.showToast("已导入：\(added.name)")
                                    } catch {
                                        settings.showToast(error.localizedDescription)
                                    }
                                }
                            }
                            .disabled(pasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
    }

    private func importFromURL() {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            settings.showToast("链接格式无效")
            return
        }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw LXBridgeError.scriptEvalFailed("无法解码 UTF-8 文本")
                }
                let added = try await settings.addCustomScript(rawJS: text, sourceURL: trimmed)
                urlInput = ""
                MolanPalette.hapticSuccess()
                settings.showToast("拉取成功：\(added.name)")
            } catch {
                settings.showToast("拉取失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 实时解析与播放流诊断页（支持一键复制全部日志）

struct ResolveDiagnosticsView: View {
    enum LogTab: String, CaseIterable, Identifiable {
        case resolve = "后端解析"
        case playback = "播放流日志"
        var id: String { rawValue }
    }

    @EnvironmentObject private var settings: AppSettingsStore
    @ObservedObject private var playLogs = PlaybackLogStore.shared
    @State private var tab: LogTab = .resolve
    @State private var entries: [ResolveTraceEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            Picker("日志类别", selection: $tab) {
                ForEach(LogTab.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            List {
                if tab == .resolve {
                    if entries.isEmpty {
                        Text("暂无解析记录，播一首歌后会显示每次命中的后端与耗时。")
                            .font(.subheadline)
                            .foregroundStyle(MolanPalette.muted)
                    } else {
                        ForEach(entries) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(entry.succeeded ? Color.green : MolanPalette.accent)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text("\(entry.backendName) · \(entry.quality.shortBadge)")
                                            .font(.caption.weight(.bold))
                                        Spacer()
                                        Text("\(entry.latencyMs) ms")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(MolanPalette.muted)
                                    }
                                    Text("\(entry.songTitle) (\(entry.platform.shortLabel))")
                                        .font(.caption2)
                                        .foregroundStyle(MolanPalette.muted)
                                    Text(entry.message)
                                        .font(.caption2)
                                        .foregroundStyle(entry.succeeded ? Color.green : MolanPalette.accent)
                                }
                            }
                        }
                    }
                } else {
                    if playLogs.lines.isEmpty {
                        Text("暂无播放流日志。")
                            .font(.subheadline)
                            .foregroundStyle(MolanPalette.muted)
                    } else {
                        ForEach(Array(playLogs.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(line.contains("失败") || line.contains("错误") || line.contains("拒绝") ? MolanPalette.accent : MolanPalette.ink)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
        .background(MolanPalette.groupedBackground.ignoresSafeArea())
        .navigationTitle("解析与播放诊断")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("复制") {
                    let resolveText = entries.prefix(40).map {
                        "[\($0.succeeded ? "OK" : "FAIL")] \($0.platform.rawValue) \($0.songTitle) | \($0.backendName) \($0.quality.rawValue) \($0.latencyMs)ms | \($0.message)"
                    }.joined(separator: "\n")
                    let combined = "=== 后端解析 ===\n\(resolveText)\n\n=== 播放流日志 ===\n\(playLogs.fullText)"
                    UIPasteboard.general.string = combined
                    MolanPalette.hapticSuccess()
                    settings.showToast("已复制全部诊断日志")
                }
                Button("清空") {
                    Task {
                        await MolanAudioResolver.shared.clearTraces()
                        entries = []
                        playLogs.clear()
                    }
                }
            }
        }
        .task {
            entries = await MolanAudioResolver.shared.recentTraces()
        }
    }
}
