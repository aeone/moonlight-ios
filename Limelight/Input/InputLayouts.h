//  InputLayouts.h
//  The input layouts bundled with the app (input-layouts/layouts/*.json, in the app as layouts/),
//  and which one is in use: the companion's Settings tab sets it, ControllerSupport applies it.

#import <Foundation/Foundation.h>
#include "InputLayout.h"

NS_ASSUME_NONNULL_BEGIN

// Posted (main thread) when the active layout changes
extern NSNotificationName const InputLayoutChangedNotification;

@interface InputLayouts : NSObject
// The bundled layouts this device may use ("iphone" or no devices), not drafts: {id, title}, by title
+ (NSArray<NSDictionary<NSString *, NSString *> *> *)available;
// The chosen layout's id (NSUserDefaults InputLayout), or nil for none: pad input passes unchanged
+ (nullable NSString *)activeId;
+ (void)setActiveId:(nullable NSString *)layoutId;
// The active layout, built for the mapping step; NULL when there is none or it can't be read
// (free() it when done)
+ (nullable ILLayout *)copyActiveLayout;
// The layout from a parsed file; NULL if it breaks SCHEMA.md (validate.py says how)
+ (nullable ILLayout *)copyLayoutFrom:(NSDictionary *)json;
@end

NS_ASSUME_NONNULL_END
