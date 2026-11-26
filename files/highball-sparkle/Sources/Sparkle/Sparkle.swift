// Only the API Highball uses. Nix updates Highball, so the updater is inert.
import Foundation

@objc public protocol SPUUpdaterDelegate: NSObjectProtocol {}

public final class SPUUpdater: NSObject {
    @objc public dynamic var canCheckForUpdates = false

    public func checkForUpdates() {}

    public func checkForUpdatesInBackground() {}
}

public final class SPUStandardUpdaterController: NSObject {
    public let updater = SPUUpdater()

    public init(startingUpdater: Bool, updaterDelegate: SPUUpdaterDelegate?, userDriverDelegate: AnyObject?) {}
}
