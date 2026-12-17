import UIKit

/// Portrait and landscape are both allowed; a take freezes whichever one it started in,
/// so turning the phone mid-recording never flips the video or the script.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var allowedOrientations: UIInterfaceOrientationMask = OrientationLock.free

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.allowedOrientations
    }
}

enum OrientationLock {
    /// An iPad lies under the glass whichever way round the rig needs, upside down included.
    static var free: UIInterfaceOrientationMask { Device.isPad ? .all : .allButUpsideDown }

    static func freezeCurrent() {
        guard let scene = activeScene else { return }
        AppDelegate.allowedOrientations = mask(for: scene.interfaceOrientation)
        refresh(scene)
    }

    static func release() {
        AppDelegate.allowedOrientations = free
        if let scene = activeScene { refresh(scene) }
    }

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    private static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return Device.isPad ? .portraitUpsideDown : .portrait
        default: return .portrait
        }
    }

    private static func refresh(_ scene: UIWindowScene) {
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}
