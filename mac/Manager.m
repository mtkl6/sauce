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
    BOOL _placedMeters;
    NSDictionary<NSString *, NSNumber *> *_pending;
}
@synthesize placedMeters = _placedMeters;

- (instancetype)initWithPreferences:(SaucePreferences *)preferences defaults:(NSUserDefaults *)defaults {
    self = [super init];
    if (self) {
        _prefs = preferences;
        _defaults = defaults;
        _meters = @{};
        NSDictionary *saved = [_defaults dictionaryForKey:storageKey];
        _second = readIDs(saved[@"second"]);
        _hidden = readIDs(saved[@"hidden"]);
        _restore = readIDs(saved[@"restore"]);
        NSMutableDictionary *pending = [NSMutableDictionary dictionary];
        if ([saved[@"pending"] isKindOfClass:NSDictionary.class]) {
            for (NSString *key in saved[@"pending"]) {
                id value = saved[@"pending"][key];
                if ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) && [value doubleValue] >= 0)
                    pending[key] = value;
            }
        }
        _pending = pending;
    }
    return self;
}

- (void)save {
    [_defaults setObject:@{@"second":_second, @"hidden":_hidden, @"restore":_restore, @"pending":_pending} forKey:storageKey];
}

- (NSDictionary *)appSlots:(NSDictionary *)flags positions:(NSDictionary *)positions {
    if (!positions && !_meters.count) return @{};
    NSMutableDictionary *slots = positions ? positions.mutableCopy : [NSMutableDictionary dictionary];
    [slots addEntriesFromDictionary:_pending];
    // macOS adds items without saved positions on the left. Keep them
    // visible in the organizer without creating positions on their behalf.
    double leading = 0;
    for (NSString *name in flags) leading = fmax(leading, [slots[name] doubleValue]);
    for (NSString *name in [flags.allKeys sortedArrayUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
        if (!slots[name] && [flags[name] boolValue]) slots[name] = @(leading += 48);
    }
    return slots;
}

- (NSArray *)inventory:(NSDictionary *)flags positions:(NSDictionary *)positions {
    NSMutableDictionary *slots = [[self appSlots:flags positions:positions] mutableCopy];
    [slots addEntriesFromDictionary:_meters];
    NSArray *all = [flags.allKeys arrayByAddingObjectsFromArray:_meters.allKeys];
    NSArray *ids = [all sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if (slots[a] && slots[b]) {
            NSComparisonResult order = [slots[b] compare:slots[a]];
            if (order != NSOrderedSame) return order;
        } else if (slots[a]) return NSOrderedAscending;
        else if (slots[b]) return NSOrderedDescending;
        return [a compare:b];
    }];
    NSMutableArray *apps = [NSMutableArray array];
    for (NSString *name in ids) [apps addObject:@{@"id":name, @"allowed":flags[name] ?: @YES}];
    return apps;
}

// Save a deferred placement only for icons whose actual status key is
// missing. Apply it once when the app registers, then follow macOS again.
- (BOOL)placeMenu:(NSArray<NSString *> *)menu positions:(NSDictionary *)positions {
    NSDictionary *updated = [_prefs placeMenu:menu meters:_meters grouped:_groupedMeters];
    if (!updated) return NO;
    NSMutableDictionary *pending = [NSMutableDictionary dictionary];
    NSMutableDictionary *meters = _meters.mutableCopy;
    for (NSString *name in menu) {
        if (_meters[name]) {
            meters[name] = updated[name];
            _placedMeters = YES;
        } else if (!positions[name]) pending[name] = updated[name];
    }
    _pending = pending;
    _meters = meters;
    return YES;
}

- (BOOL)refreshWithSwitches:(NSDictionary<NSString *, NSNumber *> *)flags
                  positions:(nullable NSDictionary<NSString *, NSNumber *> *)positions {
    if (!flags) return NO;
    _layout = plan(@{@"apps":[self inventory:flags positions:positions], @"second":_second,
                     @"hidden":_hidden, @"item":@"", @"destination":@"", @"before":@""});
    if (!_layout) return NO;
    for (NSString *name in _pending) {
        if (!positions[name] || ![_layout[@"menu"] containsObject:name]) continue;
        if ([self placeMenu:_layout[@"menu"] positions:positions]) [self save];
        break;
    }
    return YES;
}

- (BOOL)refresh {
    NSDictionary *flags = _prefs.switches;
    if (!flags) return NO;
    return [self refreshWithSwitches:flags positions:_prefs.positions];
}

// Record which icons were actually on before hiding them. A second launch
// after an unclean exit must not forget the original state.
- (BOOL)resumeWithSwitches:(NSDictionary<NSString *, NSNumber *> *)flags
                 positions:(nullable NSDictionary<NSString *, NSNumber *> *)positions {
    if (!flags) return NO;
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    NSMutableOrderedSet *restore = [NSMutableOrderedSet orderedSetWithArray:_restore];
    for (NSString *name in [_second arrayByAddingObjectsFromArray:_hidden]) {
        if ([flags[name] boolValue]) {
            changes[name] = @NO;
            [restore addObject:name];
        }
    }
    if (changes.count) {
        if (![_prefs applySwitches:changes]) return NO;
        NSMutableDictionary *updated = flags.mutableCopy;
        [updated addEntriesFromDictionary:changes];
        flags = updated;
    }
    if (![_restore isEqualToArray:restore.array]) {
        _restore = restore.array;
        [self save];
    }
    return [self refreshWithSwitches:flags positions:positions];
}

- (BOOL)resume {
    NSDictionary *flags = _prefs.switches;
    if (!flags) return NO;
    return [self resumeWithSwitches:flags positions:_prefs.positions];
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
    _placedMeters = NO;
    NSDictionary *flags = _prefs.switches;
    BOOL meter = _meters[app] != nil;
    if (!app.length || !flags || (!flags[app] && !meter)) return NO;
    NSDictionary *positions = _prefs.positions;
    NSDictionary *next = plan(@{@"apps":[self inventory:flags positions:positions],
        @"second":_second, @"hidden":_hidden, @"item":app, @"destination":section, @"before":anchor});
    if (!next) return NO;

    BOOL show = [section isEqual:@"menu"];
    BOOL wasOn = !meter && [flags[app] boolValue];
    if (!meter && show != wasOn && ![_prefs applySwitches:@{app:@(show)}]) return NO;
    if (show && positions && ![self placeMenu:next[@"menu"] positions:positions]) {
        if (!meter && !wasOn) [_prefs applySwitches:@{app:@NO}];
        return NO;
    }
    if (!show && _pending[app]) {
        NSMutableDictionary *pending = _pending.mutableCopy;
        [pending removeObjectForKey:app];
        _pending = pending;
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
