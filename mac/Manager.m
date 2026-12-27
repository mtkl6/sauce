#import "Manager.h"
#import "sauce.h"

static NSString *const storageKey = @"SauceLayout";

static NSArray<NSString *> *readIDs(id value) {
    if (![value isKindOfClass:NSArray.class]) return @[];
    for (id item in value) {
        if (![item isKindOfClass:NSString.class] || ![item length]) return @[];
    }
    return value;
}

static NSDictionary *plan(NSDictionary *input) {
    NSData *request = [NSJSONSerialization dataWithJSONObject:input options:0 error:nil];
    if (!request) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:request.length + 128];
    uint64_t size = sauce_layout(request.bytes, request.length, out.mutableBytes, out.length);
    if (blood_last_trap_code() || !size || size > 4 * 1024 * 1024) return nil;
    if (size > out.length) {
        out.length = size;
        if (sauce_layout(request.bytes, request.length, out.mutableBytes, size) != size ||
            blood_last_trap_code()) return nil;
    }
    out.length = size;
    return [NSJSONSerialization JSONObjectWithData:out options:0 error:nil];
}

@implementation SauceManager {
    SaucePreferences *_prefs;
    NSUserDefaults *_defaults;
    NSArray<NSString *> *_second;
    NSArray<NSString *> *_hidden;
    NSArray<NSString *> *_restore;
}

- (instancetype)initWithPreferences:(SaucePreferences *)preferences defaults:(NSUserDefaults *)defaults {
    self = [super init];
    if (self) {
        _prefs = preferences;
        _defaults = defaults;
        NSDictionary *saved = [_defaults dictionaryForKey:storageKey];
        _second = readIDs(saved[@"second"]);
        _hidden = readIDs(saved[@"hidden"]);
        _restore = readIDs(saved[@"restore"]);
    }
    return self;
}

- (void)save {
    [_defaults setObject:@{@"second":_second, @"hidden":_hidden, @"restore":_restore} forKey:storageKey];
}

- (NSArray *)inventory:(NSDictionary *)flags positions:(NSDictionary *)positions {
    NSArray *ids = [flags.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if (positions[a] && positions[b]) {
            NSComparisonResult order = [positions[b] compare:positions[a]];
            if (order != NSOrderedSame) return order;
        } else if (positions[a]) return NSOrderedAscending;
        else if (positions[b]) return NSOrderedDescending;
        return [a compare:b];
    }];
    NSMutableArray *apps = [NSMutableArray array];
    for (NSString *name in ids) [apps addObject:@{@"id":name, @"allowed":flags[name]}];
    return apps;
}

- (BOOL)refresh {
    NSDictionary *flags = _prefs.switches;
    if (!flags) return NO;
    _layout = plan(@{@"apps":[self inventory:flags positions:_prefs.positions], @"second":_second,
                     @"hidden":_hidden, @"item":@"", @"destination":@"", @"before":@""});
    return _layout != nil;
}

// Record which icons were actually on before hiding them. A second launch
// after an unclean exit must not forget the original state.
- (BOOL)resume {
    NSDictionary *flags = _prefs.switches;
    if (!flags) return NO;
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    NSMutableOrderedSet *restore = [NSMutableOrderedSet orderedSetWithArray:_restore];
    for (NSString *name in [_second arrayByAddingObjectsFromArray:_hidden]) {
        if ([flags[name] boolValue]) {
            changes[name] = @NO;
            [restore addObject:name];
        }
    }
    if (![_prefs applySwitches:changes]) return NO;
    _restore = restore.array;
    [self save];
    return [self refresh];
}

- (BOOL)restore {
    if (!_restore.count) return YES;
    NSDictionary *flags = _prefs.switches;
    if (!flags) return NO;
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *name in _restore) {
        if (flags[name] && ![flags[name] boolValue]) changes[name] = @YES;
    }
    if (![_prefs applySwitches:changes]) return NO;
    _restore = @[];
    [self save];
    return YES;
}

- (BOOL)moveApp:(NSString *)app to:(NSString *)section before:(NSString *)anchor {
    NSDictionary *flags = _prefs.switches;
    if (!app.length || !flags[app]) return NO;
    NSDictionary *positions = _prefs.positions;
    NSDictionary *next = plan(@{@"apps":[self inventory:flags positions:positions],
        @"second":_second, @"hidden":_hidden, @"item":app, @"destination":section, @"before":anchor});
    if (!next) return NO;

    BOOL show = [section isEqual:@"menu"];
    BOOL wasOn = [flags[app] boolValue];
    // Set an explicit position before switching a returning icon back on.
    // Without an anchor a newly visible app keeps its macOS position.
    NSArray *previousOrder = nil;
    if (show && (wasOn || anchor.length)) {
        if (!positions[app] || (anchor.length && !positions[anchor])) return NO;
        NSMutableArray *movable = [NSMutableArray array];
        for (NSString *name in next[@"menu"]) if (positions[name]) [movable addObject:name];
        previousOrder = [movable sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [positions[b] compare:positions[a]];
        }];
        if (![_prefs applyOrder:movable]) return NO;
    }
    if (show != wasOn && ![_prefs applySwitches:@{app:@(show)}]) {
        if (previousOrder) [_prefs applyOrder:previousOrder];
        return NO;
    }

    NSMutableOrderedSet *restore = [NSMutableOrderedSet orderedSetWithArray:_restore];
    if (show) [restore removeObject:app];
    else if (wasOn) [restore addObject:app];
    _restore = restore.array;
    _second = next[@"second"];
    // Do not adopt apps that were already disabled outside Sauce.
    NSMutableOrderedSet *hidden = [NSMutableOrderedSet orderedSetWithArray:_hidden];
    [hidden removeObject:app];
    if ([section isEqual:@"hidden"]) [hidden addObject:app];
    _hidden = hidden.array;
    [self save];
    return [self refresh];
}
@end
