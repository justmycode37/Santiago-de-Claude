import UIKit

/// The shortcuts of the app's icon as UIKit wants them. Each carries its address and goes the way of every other link.
enum QuickActions {
    private static let address = "url"

    static func item(_ s: IconShortcut) -> UIApplicationShortcutItem {
        let url = s.link.url.absoluteString
        return UIApplicationShortcutItem(
            type: "app.omniroute.santiago.\(url)",
            localizedTitle: s.title,
            localizedSubtitle: nil,
            icon: AppSymbol
                .isOwn(s.symbol) ? UIApplicationShortcutIcon(templateImageName: s.symbol) :
                UIApplicationShortcutIcon(systemImageName: s.symbol),
            userInfo: [address: url as NSString]
        )
    }

    @discardableResult
    static func open(_ item: UIApplicationShortcutItem) -> Bool {
        guard let link = (item.userInfo?[address] as? String).flatMap(URL.init(string:)).flatMap(AppLink.init)
        else { return false }
        AppRouter.shared.open(link)
        return true
    }
}

/// SwiftUI has no way of its own to hear of an icon's shortcut: it comes with the scene's start, or to the scene that is there. SwiftUI goes on
/// making the window; the delegate only listens.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        AppRouter.shared.wasOpenedFor = options.shortcutItem != nil || !options.urlContexts.isEmpty || !options
            .userActivities.isEmpty || options.notificationResponse != nil || OutsideStore.shared.hasWaiting
        if let item = options.shortcutItem { QuickActions.open(item) }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor item: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(QuickActions.open(item))
    }
}
