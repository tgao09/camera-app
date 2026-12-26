import CamCore
import CoreMotion
import Observation

/// The tilt of the phone, for the level line of the grid. Core Motion only runs while `follow` does.
@MainActor @Observable final class LevelModel {
    /// nil: the phone points straight up or down, or has no motion sensors, as in the Simulator.
    private(set) var level: HorizonLevel?

    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var followers = 0

    init() {}

    /// Runs until its task is cancelled.
    func follow() async {
        guard motion.isDeviceMotionAvailable else { return }
        followers += 1
        if followers == 1 {
            motion.deviceMotionUpdateInterval = 1.0 / 30
            motion.startDeviceMotionUpdates()
        }
        defer {
            // A new grid may start before the old one has ended.
            followers -= 1
            if followers == 0 {
                motion.stopDeviceMotionUpdates()
                level = nil
            }
        }
        while !Task.isCancelled {
            if let gravity = motion.deviceMotion?.gravity {
                show(gravityX: gravity.x, y: gravity.y, z: gravity.z, homeSideLeft: InterfaceSide.isHomeSideLeft)
            }
            try? await Task.sleep(for: .milliseconds(33))
        }
    }

    /// Called by `follow`, and by tests.
    func show(gravityX x: Double, y: Double, z: Double, homeSideLeft: Bool) {
        let new = HorizonLevel(gravityX: x, y: y, z: z, homeSideLeft: homeSideLeft)
        if new != level { level = new }
    }
}
