import SwiftUI
import UniformTypeIdentifiers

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
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MolanHeading(
                        eyebrow: "MOLAN / SETTINGS",
                        title: "缓存与设置",
                        subtitle: "控制缓存上限、音质策略与自定义音源。"
                    )

                    cacheHeroCard
                    qualityAndAppearanceCard
                    sourceAndDiagnosticsCard
                    aboutFooterCard
                }
                .padding(.horizontal, 22)
                .padding(.bottom, player.currentSong == nil ? 28 : 104)
            }
            .background(MolanPalette.cream.ignoresSafeArea())
            .navigationBarHidden(true)
            .onAppear {
                Task {
                    let cnt = await MolanAudioResolver.shared.cachedURLCount()
                    cache.refreshUsage(urlCacheCount: cnt)
                }
            }
        }
    }

    // MARK: - 1. 置顶薄荷绿缓存管理主卡（极简直观、一键可控）

    private var cacheHeroCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("智能缓存空间")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(MolanPalette.ink)
                    Text("自动 LRU 淘汰旧缓存 · 清理不会删除「已下载」歌曲")
                        .font(.caption)
                        .foregroundStyle(MolanPalette.muted)
                }
                Spacer()
                Text(cache.usage.formattedTotal)
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(MolanPalette.green)
            }

            if cache.maxCacheLimit != .unlimited {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: usageRatio, total: 1)
                        .tint(usageRatio > 0.85 ? MolanPalette.amber : MolanPalette.green)
                    HStack {
                        Text("已使用 \(Int(usageRatio * 100))%")
                        Spacer()
                        Text("上限 \(cache.maxCacheLimit.label)")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(MolanPalette.muted)
                }
            }

            // 分类缓存明细 + 单独快清
            HStack(spacing: 10) {
                cacheDetailTile(
                    title: "音频缓存",
                    detail: "\(cache.usage.audioCount) 首 · \(cache.usage.formattedAudio)"
                ) {
                    Task {
                        let freed = await cache.clearAudioCache()
                        MolanPalette.hapticSuccess()
                        settings.showToast("已清理音频缓存 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))")
                    }
                }
                cacheDetailTile(
                    title: "封面与歌词",
                    detail: cache.usage.formattedMeta
                ) {
                    Task {
                        let freed = await cache.clearArtworkAndLyricsCache()
                        MolanPalette.hapticSuccess()
                        settings.showToast("已清理封面与歌词 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))")
                    }
                }
            }

            // 最高缓存上限一键切换
            VStack(alignment: .leading, spacing: 8) {
                Text("最高缓存上限（超出自动清理最久未听）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MolanPalette.muted)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(CacheLimitOption.allCases) { opt in
                            MolanChipButton(title: opt.label, selected: cache.maxCacheLimit == opt) {
                                cache.maxCacheLimit = opt
                                settings.showToast("缓存上限已设为 \(opt.label)")
                            }
                        }
                    }
                }
            }

            Toggle(isOn: $cache.autoCacheWhilePlaying) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("听歌时自动缓存音频")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.ink)
                    Text("重播零延迟零流量，下载时也会直接秒速复用")
                        .font(.caption2)
                        .foregroundStyle(MolanPalette.muted)
                }
            }
            .tint(MolanPalette.green)

            Button {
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
                HStack(spacing: 8) {
                    if isCleaning {
                        ProgressView().tint(MolanPalette.onGreen)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text(isCleaning ? "正在清理…" : "一键清理全部缓存")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(MolanPrimaryButtonStyle())
            .disabled(isCleaning)
        }
        .molanHeroCard()
    }

    private func cacheDetailTile(title: String, detail: String, onClear: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MolanPalette.muted)
                Text(detail)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MolanPalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Button(action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(MolanPalette.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(MolanPalette.surface.opacity(0.82), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    // MARK: - 2. 音质与外观设置卡片

    private var qualityAndAppearanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("音质与外观")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolanPalette.muted)

            VStack(spacing: 0) {
                rowPicker(title: "默认播放音质", selection: $settings.playQuality, items: AudioQuality.pickerChoices) { $0.displayName }
                Divider().padding(.leading, 16)
                rowPicker(title: "默认下载音质", selection: $settings.downloadQuality, items: AudioQuality.pickerChoices) { $0.displayName }
                Divider().padding(.leading, 16)
                Toggle(isOn: $settings.autoQualityFallback) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("无损缺失时自动降级")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(MolanPalette.ink)
                        Text("保障点开就能播，避免因无高音质报错")
                            .font(.caption2)
                            .foregroundStyle(MolanPalette.muted)
                    }
                }
                .tint(MolanPalette.green)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                Divider().padding(.leading, 16)
                rowPicker(title: "界面外观", selection: $settings.appearance, items: AppearanceMode.allCases) { $0.displayName }
            }
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(MolanPalette.border, lineWidth: 1)
            )
        }
    }

    private func rowPicker<T: Hashable & Identifiable>(
        title: String,
        selection: Binding<T>,
        items: [T],
        label: @escaping (T) -> String
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MolanPalette.ink)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(items) { item in
                    Text(label(item)).tag(item)
                }
            }
            .tint(MolanPalette.green)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 3. 自定义音源热扩展与解析诊断

    private var sourceAndDiagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("音源引擎与扩展")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MolanPalette.muted)

            VStack(spacing: 0) {
                NavigationLink {
                    CustomScriptsView()
                } label: {
                    navRow(
                        icon: "doc.text.fill",
                        title: "自定义洛雪 JS 音源",
                        subtitle: settings.customScripts.isEmpty
                            ? "支持导入新版 .js 音源脚本热扩展"
                            : "已导入 \(settings.customScripts.count) 个脚本（启用 \(settings.customScripts.filter(\.isEnabled).count) 个）"
                    )
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 56)

                NavigationLink {
                    ResolveDiagnosticsView()
                } label: {
                    navRow(
                        icon: "waveform.path.ecg",
                        title: "解析诊断记录",
                        subtitle: "查看每次播歌命中的后端、延迟与缓存状态"
                    )
                }
                .buttonStyle(.plain)
            }
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(MolanPalette.border, lineWidth: 1)
            )
        }
    }

    private func navRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(MolanPalette.green)
                .frame(width: 34, height: 34)
                .background(MolanPalette.mint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MolanPalette.ink)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(MolanPalette.muted)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MolanPalette.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    private var aboutFooterCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("墨澜音乐 · Molan Lite v1.0.2")
                .font(.caption.weight(.bold))
                .foregroundStyle(MolanPalette.ink)
            Text("基于墨澜音源 v2.4.0 架构全原生 Swift 净化重写，移除混淆与云端追踪，保留纯本地缓存与洛雪自定义 JS 音源兼容。")
                .font(.caption2)
                .foregroundStyle(MolanPalette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .molanCard(cornerRadius: 18, padding: 14)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // 优先级选择
                VStack(alignment: .leading, spacing: 10) {
                    Text("调度优先级")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)
                    Picker("优先级", selection: $settings.customPriority) {
                        ForEach(CustomScriptPriority.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .molanCard(cornerRadius: 20, padding: 8)
                }

                // 3 种极简导入入口
                VStack(alignment: .leading, spacing: 12) {
                    Text("导入新版洛雪 .js 音源")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)

                    HStack(spacing: 10) {
                        Button {
                            showImporter = true
                        } label: {
                            Label("选 .js 文件", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(MolanPrimaryButtonStyle())

                        Button {
                            showPasteSheet = true
                        } label: {
                            Label("粘贴脚本", systemImage: "doc.on.clipboard")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MolanPalette.green)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(MolanPalette.mint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 8) {
                        TextField("粘贴 raw.githubusercontent.com 等 .js 链接", text: $urlInput)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Button {
                            importFromURL()
                        } label: {
                            if isImporting {
                                ProgressView().tint(MolanPalette.onGreen)
                            } else {
                                Text("拉取")
                                    .font(.caption.weight(.bold))
                            }
                        }
                        .foregroundStyle(MolanPalette.onGreen)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(MolanPalette.green, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .disabled(isImporting || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                // 已导入列表
                VStack(alignment: .leading, spacing: 10) {
                    Text("已导入脚本 · \(settings.customScripts.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MolanPalette.muted)

                    if settings.customScripts.isEmpty {
                        Text("尚未导入自定义脚本。内置纯净版墨澜引擎已默认生效；若未来有新音源脚本，随时可在此热导入。")
                            .font(.caption)
                            .foregroundStyle(MolanPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .molanCard(cornerRadius: 18, padding: 16)
                    } else {
                        ForEach(settings.customScripts) { script in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(script.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(MolanPalette.ink)
                                        Text("v\(script.version)")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(MolanPalette.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(MolanPalette.mint, in: Capsule())
                                    }
                                    Text(script.descriptionText)
                                        .font(.caption2)
                                        .foregroundStyle(MolanPalette.muted)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { script.isEnabled },
                                    set: { _ in settings.toggleScript(script.id) }
                                ))
                                .labelsHidden()
                                .tint(MolanPalette.green)
                            }
                            .molanCard(cornerRadius: 18, padding: 14)
                            .contextMenu {
                                Button(role: .destructive) {
                                    settings.removeScript(script.id)
                                    settings.showToast("已移除脚本 \(script.name)")
                                } label: {
                                    Label("删除脚本", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(MolanPalette.cream.ignoresSafeArea())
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
                VStack(spacing: 12) {
                    TextEditor(text: $pasteCode)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(8)
                        .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: 14))
                        .padding()
                }
                .background(MolanPalette.cream.ignoresSafeArea())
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
                settings.showToast("拉取并导入成功：\(added.name)")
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    ForEach(LogTab.allCases) { item in
                        MolanChipButton(title: item.rawValue, selected: tab == item) {
                            tab = item
                        }
                    }
                    Spacer()
                }

                if tab == .resolve {
                    if entries.isEmpty {
                        Text("暂无解析记录，去「发现」播一首歌看看命中了哪个后端吧。")
                            .font(.subheadline)
                            .foregroundStyle(MolanPalette.muted)
                            .frame(maxWidth: .infinity)
                            .molanCard(padding: 24)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(entries) { entry in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(entry.succeeded ? MolanPalette.green : MolanPalette.crimson)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text("\(entry.backendName) · \(entry.quality.shortBadge)")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(MolanPalette.ink)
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
                                            .foregroundStyle(entry.succeeded ? MolanPalette.green : MolanPalette.crimson)
                                    }
                                }
                                .molanCard(cornerRadius: 16, padding: 12)
                            }
                        }
                    }
                } else {
                    if playLogs.lines.isEmpty {
                        Text("暂无播放流日志，点击任意歌曲起播后会自动记录 HTTP 状态、魔数、UTI 修正与播放状态。")
                            .font(.subheadline)
                            .foregroundStyle(MolanPalette.muted)
                            .frame(maxWidth: .infinity)
                            .molanCard(padding: 24)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(playLogs.lines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(line.contains("失败") || line.contains("错误") || line.contains("拒绝") ? MolanPalette.crimson : MolanPalette.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .molanCard(cornerRadius: 16, padding: 14)
                    }
                }
            }
            .padding(20)
        }
        .background(MolanPalette.cream.ignoresSafeArea())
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
