// Copied from jackdaw, App/Support/ObjCCatch.h, MIT, (c) 2026 amirite.
// https://github.com/amiriteorg/jackdaw, commit 387ec22836f6ee86a9f0c4f44d1e6119a0c15884. Only this comment was added.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block`, catching any Objective-C exception it raises. Some AVFoundation calls
/// (startRecordingToOutputFileURL:…) throw NSExceptions, which Swift cannot catch and
/// which otherwise abort the app. Returns nil on success, or the exception.
FOUNDATION_EXPORT NSException *_Nullable JDCatchException(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
