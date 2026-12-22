#ifndef EscapeBridge_h
#define EscapeBridge_h
#import <Foundation/Foundation.h>
#import "WQAccess.h"
#import "WQHotdog.h"
#import "WQCore.h"

NS_ASSUME_NONNULL_BEGIN
BOOL esc_grant(NSString *path);
NSArray<NSString *> * _Nullable esc_list(NSString *dir);
NSData * _Nullable esc_read(NSString *path, NSUInteger maxBytes);
NSString *esc_status(void);
NSString * _Nullable esc_container_label(NSString *path);
NSString * _Nullable esc_bundle_id_for_container(NSString *path);
NSString * _Nullable esc_display_name(NSString *bundleID);
void esc_load_display_names(void);
NSString * _Nullable esc_group_id(NSString *path);
NSString *esc_group_folders_json(void);
NS_ASSUME_NONNULL_END
#endif
