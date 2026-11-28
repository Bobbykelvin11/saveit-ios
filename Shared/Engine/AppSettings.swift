import Foundation
import Combine

/// User settings. Stored in this process's UserDefaults: a free Apple ID strips App Groups,
/// so the app and the share extension each keep their own copy.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var quality: Quality { didSet { d.set(quality.rawValue, forKey: "quality") } }
    @Published var cobaltInstances: [String] { didSet { d.set(cobaltInstances, forKey: "cobaltInstances") } }
    @Published var customServer: String { didSet { d.set(customServer, forKey: "customServer") } }
    @Published var customKey: String { didSet { d.set(customKey, forKey: "customKey") } }
    @Published var autoClipboard: Bool { didSet { d.set(autoClipboard, forKey: "autoClipboard") } }
    /// Share extension: skip the in-sheet download and always open the app.
    @Published var alwaysOpenApp: Bool { didSet { d.set(alwaysOpenApp, forKey: "alwaysOpenApp") } }

    private init() {
        quality = Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .best
        cobaltInstances = (d.array(forKey: "cobaltInstances") as? [String]) ?? ResolverConfig.defaultInstances
        customServer = d.string(forKey: "customServer") ?? ""
        customKey = d.string(forKey: "customKey") ?? ""
        autoClipboard = d.object(forKey: "autoClipboard") as? Bool ?? false
        alwaysOpenApp = d.object(forKey: "alwaysOpenApp") as? Bool ?? false
    }

    func resolverConfig(quality q: Quality? = nil) -> ResolverConfig {
        ResolverConfig(cobaltInstances: cobaltInstances, customServer: customServer, customKey: customKey, quality: q ?? quality)
    }

    /// Moves a server that just worked to the front so it's tried first next time.
    func promote(_ base: String) {
        DispatchQueue.main.async {
            guard let i = self.cobaltInstances.firstIndex(of: base), i > 0 else { return }
            var list = self.cobaltInstances
            list.remove(at: i)
            list.insert(base, at: 0)
            self.cobaltInstances = list
        }
    }

    func addInstance(_ raw: String) -> Bool {
        guard let s = ResolverConfig.normalizeServer(raw), !cobaltInstances.contains(s) else { return false }
        cobaltInstances.append(s)
        return true
    }

    func resetInstances() { cobaltInstances = ResolverConfig.defaultInstances }
}
