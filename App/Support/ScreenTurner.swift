import CamCore
import CoreMotion
import Observation
import UIKit

/// Gravity, for everything that wants to know how the phone is held. One for the whole app, as Apple asks.
/// Core Motion only runs while somebody does.
@MainActor final class PhoneMotion {
    static let shared = PhoneMotion()

    private let motion = CMMotionManager()
    private var users = 0

    /// nil without motion sensors, as in the Simulator, and for a moment after `begin`.
    var gravity: CMAcceleration? { motion.deviceMotion?.gravity }

    /// Every `begin` needs its `end`.
    func begin() {
        users += 1
        guard users == 1, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates()
    }

    func end() {
        users -= 1
        if users == 0 { motion.stopDeviceMotionUpdates() }
    }
}

/// Turns the screen by gravity. iOS would do it too, but not while the rotation lock in Control Center is on, and then a
/// camera held sideways would show everything lying on its side.
@MainActor @Observable final class ScreenTurner {
    enum Hold { case free, asItIs, sideways }

    /// What iOS may turn to. `SceneDelegate` hands it on.
    static private(set) var allowed = UIInterfaceOrientationMask.allButUpsideDown

    /// How the screen stands now.
    private(set) var turn = InterfaceSide.turn
    /// How the phone is held. It starts upright, for a phone that lies flat.
    @ObservationIgnored private var held = ScreenTurn.upright

    /// Runs until its task is cancelled. `hold` is asked every time.
    func follow(hold: @MainActor () -> Hold) async {
        PhoneMotion.shared.begin()
        defer { PhoneMotion.shared.end() }
        var asked = ContinuousClock.now
        while !Task.isCancelled {
            let gravity = PhoneMotion.shared.gravity
            if let gravity { held = held.following(gravityX: gravity.x, y: gravity.y, z: gravity.z) }
            if let new = Self.mask(for: gravity == nil ? nil : held, hold: hold()),
               // iOS can miss a request, for one while the app is just opening, so ask again.
               new != Self.allowed || (!new.contains(turn.mask) && ContinuousClock.now - asked > .seconds(1)) {
                Self.allowed = new
                Self.apply()
                asked = .now
            }
            refresh()
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Reads how the screen stands.
    func refresh() {
        let now = InterfaceSide.turn
        if now != turn { turn = now }
    }

    /// nil = no change. `held` nil: nobody knows how the phone is held, so iOS decides.
    static func mask(for held: ScreenTurn?, hold: Hold) -> UIInterfaceOrientationMask? {
        switch (hold, held) {
        case (.asItIs, _): nil
        case (.free, nil): .allButUpsideDown
        case (.sideways, nil): .landscape
        case (.free, .upright): .portrait
        case (_, .homeLeft): .landscapeLeft
        case (.sideways, .upright), (_, .homeRight): .landscapeRight
        }
    }

    private static func apply() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            // `@Sendable`, because iOS doesn't say on which queue it calls.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed)) { @Sendable error in
                Log.warning(.app, "the screen didn't turn", ["error": "\(error)"])
            }
        }
    }
}

private extension ScreenTurn {
    var mask: UIInterfaceOrientationMask {
        switch self {
        case .homeRight: .landscapeRight
        case .upright: .portrait
        case .homeLeft: .landscapeLeft
        }
    }
}

/// Only there to give the scene its delegate, which SwiftUI has no other way for.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask { ScreenTurner.allowed }
}
