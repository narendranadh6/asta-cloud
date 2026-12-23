import UIKit

/// Opens Brave, the YouTube app or Safari through UIApplication.
@MainActor
final class SystemExternalOpener: ExternalOpener {
    func canOpen(_ url: URL) -> Bool {
        UIApplication.shared.canOpenURL(url)
    }

    func open(_ url: URL) async -> Bool {
        await UIApplication.shared.open(url)
    }
}
