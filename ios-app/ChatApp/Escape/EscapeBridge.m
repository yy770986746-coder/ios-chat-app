#import "EscapeBridge.h"

BOOL esc_grant(NSString *path) {
    return wq_grant(path) ? YES : NO;
}

NSArray<NSString *> * _Nullable esc_list(NSString *dir) {
    NSString *err = nil;
    NSArray<NSString *> *r = wq_list(dir, &err);
    if (!r) {
        NSString *st = wq_hotdog_status();
        wq_log(@"[TatoTalk-Escape] list failed %@: %@ (hotd0g: %@)", dir, err ?: @"?", st ?: @"?");
    }
    return r;
}

NSData * _Nullable esc_read(NSString *path, NSUInteger maxBytes) {
    NSString *err = nil;
    NSData *d = wq_read(path, maxBytes, &err);
    if (!d) {
        wq_log(@"[TatoTalk-Escape] read failed %@: %@ (hotd0g: %@)", path, err ?: @"?", wq_hotdog_status() ?: @"?");
    }
    return d;
}

NSString *esc_status(void) {
    return wq_hotdog_status() ?: @"unknown";
}
