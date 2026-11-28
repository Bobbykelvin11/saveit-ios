import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        if identifier == Downloader.backgroundID {
            Downloader.backgroundCompletion = completionHandler
            _ = Downloader.app // re-attach to the session
        } else {
            completionHandler()
        }
    }
}

@main
struct SaveItApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var manager = DownloadManager()
    @StateObject private var settings = AppSettings.shared

    var body: some Scene {
        WindowGroup {
            TabView {
                ContentView()
                    .tabItem { Label("Download", systemImage: "arrow.down.circle.fill") }
                StoriesView()
                    .tabItem { Label("Stories", systemImage: "circle.dashed.inset.filled") }
            }
                .environmentObject(manager)
                .environmentObject(settings)
                .tint(Brand.accent)
                .onOpenURL { url in
                    if let link = LinkDetector.parseDeepLink(url) {
                        manager.start(link.url, quality: link.quality)
                    } else if url.scheme?.hasPrefix("http") == true {
                        manager.start(url)
                    }
                }
        }
    }
}

enum Brand {
    static let accent = Color(red: 0.18, green: 0.48, blue: 1.0)      // #2E7BFF
    static let accent2 = Color(red: 0.42, green: 0.30, blue: 1.0)     // #6B4DFF
    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
}
