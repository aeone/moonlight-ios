//  InputLayouts.m

#import "InputLayouts.h"
#import "Logger.h"

NSNotificationName const InputLayoutChangedNotification = @"InputLayoutChanged";

static NSString *const ActiveKey = @"InputLayout";
static NSString *const Device = @"iphone";

@implementation InputLayouts

+ (NSArray<NSDictionary *> *)bundled {
    NSString *dir = [[NSBundle mainBundle] pathForResource:@"layouts" ofType:nil];
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
        if (![f.pathExtension isEqualToString:@"json"]) continue;
        NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class] || ![json[@"id"] isKindOfClass:NSString.class]) continue;
        [all addObject:json];
    }
    return all;
}

+ (BOOL)forThisDevice:(NSDictionary *)json {
    if ([json[@"draft"] isEqual:@YES]) return NO;
    NSArray *devices = json[@"devices"];
    return ![devices isKindOfClass:NSArray.class] || [devices containsObject:Device];
}

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)available {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *j in [self bundled]) {
        if (![self forThisDevice:j]) continue;
        NSString *title = [j[@"title"] isKindOfClass:NSString.class] ? j[@"title"] : j[@"id"];
        [out addObject:@{@"id": j[@"id"], @"title": title}];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"title"] localizedCaseInsensitiveCompare:b[@"title"]];
    }];
    return out;
}

+ (NSString *)activeId {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:ActiveKey];
    return s.length ? s : nil;
}

+ (void)setActiveId:(NSString *)layoutId {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (layoutId.length) [d setObject:layoutId forKey:ActiveKey]; else [d removeObjectForKey:ActiveKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:InputLayoutChangedNotification object:nil];
}

+ (ILLayout *)copyActiveLayout {
    NSString *want = [self activeId];
    if (!want) return NULL;
    for (NSDictionary *j in [self bundled]) {
        if ([j[@"id"] isEqualToString:want] && [self forThisDevice:j]) return [self copyLayoutFrom:j];
    }
    return NULL;
}

// One "bindings" object into a layer; NO if anything in it is not SCHEMA.md's
static BOOL FillLayer(ILLayer *layer, id bindings) {
    if (bindings == nil) return YES;
    if (![bindings isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *name in bindings) {
        if ([name isEqualToString:@"$comment"]) continue;
        uint32_t bit = il_button_named(name.UTF8String);
        NSDictionary *b = bindings[name];
        if (!bit || ![b isKindOfClass:NSDictionary.class]) return NO;
        int i = 0;
        while ((bit >> i) > 1) i++;
        ILBinding *out = &layer->bind[i];
        BOOL ok;
        if ([b[@"pad"] isKindOfClass:NSString.class]) ok = il_binding_pad(out, [b[@"pad"] UTF8String]);
        else if ([b[@"key"] isKindOfClass:NSString.class]) ok = il_binding_key(out, [b[@"key"] UTF8String]);
        else if ([b[@"mouse"] isKindOfClass:NSString.class]) ok = il_binding_mouse(out, [b[@"mouse"] UTF8String]);
        else if ([b[@"none"] isEqual:@YES]) { il_binding_none(out); ok = YES; }
        else ok = NO;
        if (!ok) return NO;
    }
    return YES;
}

+ (ILLayout *)copyLayoutFrom:(NSDictionary *)json {
    if (![json[@"schema"] isEqual:@1]) return NULL;
    ILLayout *l = calloc(1, sizeof(ILLayout));
    il_layout_init(l);
    BOOL ok = FillLayer(&l->layer[0], json[@"bindings"]);
    NSArray *layers = json[@"layers"] ?: @[];
    if (![layers isKindOfClass:NSArray.class]) ok = NO;
    for (NSDictionary *layer in ok ? layers : @[]) {
        uint32_t hold = [layer isKindOfClass:NSDictionary.class] && [layer[@"hold"] isKindOfClass:NSString.class]
                      ? il_button_named([layer[@"hold"] UTF8String]) : 0;
        int k = il_layout_add_layer(l, hold);
        if (k < 0 || !FillLayer(&l->layer[k], layer[@"bindings"])) { ok = NO; break; }
    }
    if (!ok) {
        Log(LOG_W, @"Input layout %@ does not fit input-layouts/SCHEMA.md: not used", json[@"id"]);
        free(l);
        return NULL;
    }
    return l;
}

@end
