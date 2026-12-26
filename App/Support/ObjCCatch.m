// Copied from jackdaw, App/Support/ObjCCatch.m, MIT, (c) 2026 amirite.
// https://github.com/amiriteorg/jackdaw, commit 387ec22836f6ee86a9f0c4f44d1e6119a0c15884. Only this comment was added.

#import "ObjCCatch.h"

NSException *_Nullable JDCatchException(NS_NOESCAPE void (^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        return exception;
    }
}
