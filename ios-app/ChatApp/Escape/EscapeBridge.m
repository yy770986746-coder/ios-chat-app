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

NSString * _Nullable esc_container_label(NSString *path) {
    return wq_container_label(path);
}

NSString * _Nullable esc_bundle_id_for_container(NSString *path) {
    return wq_bundle_id_for_container(path);
}

NSString * _Nullable esc_display_name(NSString *bundleID) {
    return wq_display_name(bundleID);
}

void esc_load_display_names(void) {
    wq_load_display_names();
}

NSString * _Nullable esc_group_id(NSString *path) {
    return wq_group_id_for_container(path);
}

NSString *esc_group_folders_json(void) {
    NSDictionary<NSString *, NSString *> *d = wq_ls_group_folders();
    if (!d) return @"{}";
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    return j ? [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding] ?: @"{}" : @"{}";
}
