import Foundation
import SwiftUI

/// 全局用户设置与自定义洛雪 JS 音源配置中心（逻辑简洁、自动落盘）
@MainActor
final class AppSettingsStore: ObservableObject {
    static let shared = AppSettingsStore()

    @Published var appearance: AppearanceMode {
        didSet { saveValue(appearance.rawValue, key: Keys.appearance) }
    }
    @Published var playQuality: AudioQuality {
        didSet { saveValue(playQuality.rawValue, key: Keys.playQuality) }
    }
    @Published var downloadQuality: AudioQuality {
        didSet { saveValue(downloadQuality.rawValue, key: Keys.downloadQuality) }
    }
    @Published var autoQualityFallback: Bool {
        didSet { UserDefaults.standard.set(autoQualityFallback, forKey: Keys.autoFallback) }
    }
    @Published var customPriority: CustomScriptPriority {
        didSet { saveValue(customPriority.rawValue, key: Keys.customPriority) }
    }
    @Published var customScripts: [CustomLXScript] = [] {
        didSet { persistScripts() }
    }

    /// 全局极简轻提示（底部悬浮胶囊，2.2 秒自动消失）
    @Published var toastMessage: String?
    private var toastTask: Task<Void, Never>?

    private enum Keys {
        static let appearance = "molan.settings.appearance"
        static let playQuality = "molan.settings.playQuality"
        static let downloadQuality = "molan.settings.downloadQuality"
        static let autoFallback = "molan.settings.autoFallback"
        static let customPriority = "molan.settings.customPriority"
    }

    private let scriptsFile: URL

    var preferredColorScheme: ColorScheme? {
        switch appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private init() {
        self.scriptsFile = DownloadPaths.appSupportDirectory.appendingPathComponent("custom_lx_scripts.json")
        let ud = UserDefaults.standard
        self.appearance = AppearanceMode(rawValue: ud.string(forKey: Keys.appearance) ?? "") ?? .system
        self.playQuality = AudioQuality(rawValue: ud.string(forKey: Keys.playQuality) ?? "") ?? .k320
        self.downloadQuality = AudioQuality(rawValue: ud.string(forKey: Keys.downloadQuality) ?? "") ?? .flac
        self.autoQualityFallback = ud.object(forKey: Keys.autoFallback) == nil ? true : ud.bool(forKey: Keys.autoFallback)
        self.customPriority = CustomScriptPriority(rawValue: ud.string(forKey: Keys.customPriority) ?? "") ?? .builtInFirst
        loadScripts()
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                self?.toastMessage = nil
            }
        }
    }

    func addCustomScript(rawJS: String, sourceURL: String? = nil, fallbackName: String = "自定义音源") async throws -> CustomLXScript {
        let trimmed = rawJS.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LXBridgeError.scriptEvalFailed("脚本内容为空")
        }
        let meta = LXScriptBridge.parseHeaderMetadata(from: trimmed, fallbackName: fallbackName)
        let script = CustomLXScript(
            name: meta.name,
            version: meta.version,
            author: meta.author,
            descriptionText: meta.description,
            rawScript: trimmed,
            isEnabled: true,
            sourceURL: sourceURL
        )
        _ = try await LXScriptBridge.shared.validateScript(script)
        customScripts.insert(script, at: 0)
        return script
    }

    func toggleScript(_ id: UUID) {
        guard let idx = customScripts.firstIndex(where: { $0.id == id }) else { return }
        customScripts[idx].isEnabled.toggle()
        LXScriptBridge.shared.resetRuntime()
    }

    func removeScript(_ id: UUID) {
        customScripts.removeAll { $0.id == id }
        LXScriptBridge.shared.resetRuntime()
    }

    private func saveValue(_ value: String, key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    private func loadScripts() {
        if let data = try? Data(contentsOf: scriptsFile),
           let list = try? JSONDecoder().decode([CustomLXScript].self, from: data) {
            customScripts = list
        }
    }

    private func persistScripts() {
        if let data = try? JSONEncoder().encode(customScripts) {
            try? data.write(to: scriptsFile, options: .atomic)
        }
    }
}
