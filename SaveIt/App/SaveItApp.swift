import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Notifier.registerCategories()
        JobEngine.shared.registerBackgroundTask()   // must happen before launch finishes
        JobEngine.shared.start()                    // also on background launches: re-attaches the download session
        return true
    }

    /// iOS relaunches the app in the background when downloads finished while it was suspended or killed.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        if identifier == Downloader.backgroundID {
            JobEngine.shared.handleBackgroundEvents(completion: completionHandler)
        } else {
            completionHandler()
        }
    }

    // show banners even while SaveIt is open
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Tapping "Retry" (or a "tap to finish" notice) puts the link back in the queue.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let raw = info[Notifier.retryURLKey] as? String, let url = URL(string: raw),
           response.actionIdentifier == Notifier.retryAction || response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            JobEngine.shared.enqueue(url, origin: .notification)
        }
    }
}

/// First launch: ask for notifications, then for add-only Photos access, so background saves can work later.
enum FirstRun {
    static func run() async {
        let key = "askedPermissionsV12"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        await Notifier.requestAuthorization()
        _ = try? await PhotoSaver.ensureAccess()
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
                .task { await FirstRun.run() }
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
