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
NS_ASSUME_NONNULL_END
#endif
