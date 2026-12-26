import Foundation
import Testing
@testable import ProCam

@Test func infoPlistCarriesWhatThePhoneNeeds() {
    #expect(AppInfo.version != "unknown")
    #expect(AppInfo.build != "unknown")
    #expect(AppInfo.commit != "unknown")
    #expect(Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil)
    #expect(Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool == true)
}
