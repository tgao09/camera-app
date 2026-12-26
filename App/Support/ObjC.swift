import Foundation

/// An Objective-C exception, caught and turned into a Swift error.
struct ObjCError: LocalizedError, Equatable {
    let call: String        // the name given to `ObjC.catching`
    let exception: String   // "NSInvalidArgumentException"
    let reason: String

    var errorDescription: String? { "iOS refused a step (\(call)). The report has the details." }
}

enum ObjC {
    /// Runs one Apple call that may raise an Objective-C exception, which Swift can't catch by itself.
    /// Keep `body` to that single call: an exception that crosses more Swift code can leak or corrupt state.
    @discardableResult
    static func catching<Result>(_ name: String, _ body: () -> Result) throws -> Result {
        var result: Result?
        let exception = JDCatchException { result = body() }
        if let result, exception == nil { return result }
        let error = ObjCError(call: name, exception: exception?.name.rawValue ?? "none",
                              reason: exception?.reason ?? "no reason given")
        Log.error(.system, "exception caught", ["call": name, "exception": error.exception, "reason": error.reason])
        throw error
    }
}
