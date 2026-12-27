import CamCore
import Darwin
import Foundation
import UIKit

/// Facts about the phone, without its name or anything about its owner.
struct DeviceInfo: Codable, Hashable, Sendable {
    var model: String           // "iPhone19,2"
    var ios: String
    var iosBuild: String
    var freeBytes: Int64?
    var battery: Double?        // 0...1, nil = unknown, as in the Simulator
    var lowPower: Bool
    var thermal: ThermalLevel

    static let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? systemValue("hw.machine")
    /// Changes with every iOS update, betas included. Layout results and calibrations are tied to it.
    static let iosBuild = systemValue("kern.osversion")
    /// What the app remembers about ways of recording belongs to an iOS build and to how the app records.
    /// Raise the number when a way of recording is fixed, so that phones where it failed try it again.
    static let layoutKey = iosBuild + "/2"

    @MainActor static func current() -> DeviceInfo {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        return DeviceInfo(model: model, ios: device.systemVersion, iosBuild: iosBuild, freeBytes: freeBytes(),
                          battery: device.batteryLevel < 0 ? nil : Double(device.batteryLevel),
                          lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                          thermal: ThermalLevel(ProcessInfo.processInfo.thermalState))
    }

    /// Free space for files the person asked for. iOS makes room by clearing caches, so this is more than the plain value.
    static func freeBytes() -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
        return try? URL.documentsDirectory.resourceValues(forKeys: keys).volumeAvailableCapacityForImportantUsage
    }

    private static func systemValue(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

extension ThermalLevel {
    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .critical
        }
    }
}
