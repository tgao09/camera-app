import CamCore
import Observation

/// The tilt of the phone, for the level line of the grid. Core Motion only runs while `follow` does.
@MainActor @Observable final class LevelModel {
    /// nil: the phone points straight up or down, or has no motion sensors, as in the Simulator.
    private(set) var level: HorizonLevel?

    @ObservationIgnored private var followers = 0

    init() {}

    /// Runs until its task is cancelled.
    func follow() async {
        PhoneMotion.shared.begin()
        followers += 1
        defer {
            PhoneMotion.shared.end()
            // A new grid may start before the old one has ended.
            followers -= 1
            if followers == 0 { level = nil }
        }
        while !Task.isCancelled {
            if let gravity = PhoneMotion.shared.gravity {
                show(gravityX: gravity.x, y: gravity.y, z: gravity.z, turn: InterfaceSide.turn)
            }
            try? await Task.sleep(for: .milliseconds(33))
        }
    }

    /// Called by `follow`, and by tests.
    func show(gravityX x: Double, y: Double, z: Double, turn: ScreenTurn) {
        let new = HorizonLevel(gravityX: x, y: y, z: z, turn: turn)
        if new != level { level = new }
    }
}
