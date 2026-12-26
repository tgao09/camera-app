import Foundation
import Testing
@testable import ProCam

@Test func anExceptionBecomesASwiftError() throws {
    let error = #expect(throws: ObjCError.self) {
        try ObjC.catching("test call") {
            NSException(name: .invalidArgumentException, reason: "not allowed", userInfo: nil).raise()
        }
    }
    #expect(error == ObjCError(call: "test call", exception: "NSInvalidArgumentException", reason: "not allowed"))
}

@Test func aCallWithoutExceptionReturnsItsResult() throws {
    let number = try ObjC.catching("number") { 7 }
    let nothing: Int? = try ObjC.catching("nil") { nil }
    #expect(number == 7)
    #expect(nothing == nil)
}
