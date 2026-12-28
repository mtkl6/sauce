#import "Preferences.h"
#import <math.h>

static NSString *const visibilityKey = @"trackedApplications";
static NSString *const positionsKey = @"TrailingItemPreferredPositions";

static BOOL flag(id value) {
    return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

// Read from the preference service, never overwrite a whole plist. Require
// the existing file and reject links, including when a grant has gone stale.
static id readValue(NSURL *url, NSString *key) {
    if (!url.isFileURL) return nil;
    NSURL *file = [url URLByAppendingPathExtension:@"plist"];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:file.path error:nil];
    if (![attrs.fileType isEqual:NSFileTypeRegular]) return nil;
    NSString *domain = url.path;
    if (!CFPreferencesSynchronize((__bridge CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)) return nil;
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key, (__bridge CFStringRef)domain,
                                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}

static BOOL replaceValue(NSURL *url, NSString *key, id original, id revised) {
    if (!original || !revised || ![readValue(url, key) isEqual:original]) return NO;
    if ([original isEqual:revised]) return YES;
    NSString *domain = url.path;
    CFPreferencesSetValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)revised,
                          (__bridge CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!CFPreferencesSynchronize((__bridge CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)) return NO;
    id verified = CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key, (__bridge CFStringRef)domain,
                                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    return [verified isEqual:revised];
}

// Control Center stores alternating identities and records in a binary plist.
// Leave unrecognized identities intact and exclude ambiguous duplicates.
static NSString *bundleID(id identity) {
    if (![identity isKindOfClass:NSDictionary.class]) return nil;
    id bundle = identity[@"bundle"];
    if (![bundle isKindOfClass:NSDictionary.class]) return nil;
    id name = bundle[@"_0"];
    if (![name isKindOfClass:NSString.class] || ![name length]) return nil;
    if ([name hasPrefix:@"com.apple."] || [name isEqual:NSBundle.mainBundle.bundleIdentifier]) return nil;
    return name;
}

static NSArray *decode(id data, NSMutableDictionary<NSString *, NSNumber *> *indices) {
    if (![data isKindOfClass:NSData.class] || [data length] > 4 * 1024 * 1024) return nil;
    id rows = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    if (![rows isKindOfClass:NSArray.class] || [rows count] % 2) return nil;
    NSMutableSet *seen = [NSMutableSet set];
    for (NSUInteger i = 0; i < [rows count]; i += 2) {
        NSString *name = bundleID(rows[i]);
        if (!name) continue;
        id record = rows[i + 1];
        if ([seen containsObject:name]) {
            [indices removeObjectForKey:name];
            continue;
        }
        [seen addObject:name];
        if ([record isKindOfClass:NSDictionary.class] && flag(record[@"isAllowed"])) {
            indices[name] = @(i + 1);
        }
    }
    return rows;
}

// Only move unambiguous status:<bundle>::<name> slots, never system modules.
// An app with several items keeps its internal ordering.
static NSDictionary *slotsByApp(NSDictionary *table, NSDictionary *owners) {
    if (![table isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *slots = [NSMutableDictionary dictionary];
    for (NSString *key in table) {
        if (![key hasPrefix:@"status:"]) continue;
        NSRange delimiter = [key rangeOfString:@"::" options:0 range:NSMakeRange(7, key.length - 7)];
        if (delimiter.location == NSNotFound || delimiter.location <= 7) continue;
        NSString *owner = [key substringWithRange:NSMakeRange(7, delimiter.location - 7)];
        if ([owner hasPrefix:@"com.apple."] || [owner isEqual:NSBundle.mainBundle.bundleIdentifier]) continue;
        if ([owner isEqual:@"Sauce"] || [owner isEqual:@"local.sauce.menubar"]) continue;
        owner = owners[owner] ?: owner;
        NSNumber *number = table[key];
        if (![number isKindOfClass:NSNumber.class] || flag(number) ||
            !isfinite(number.doubleValue) || number.doubleValue < 0) continue;
        if (!slots[owner]) slots[owner] = [NSMutableArray array];
        [slots[owner] addObject:key];
    }
    for (NSMutableArray *keys in slots.allValues) {
        [keys sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSComparisonResult order = [table[b] compare:table[a]];
            return order == NSOrderedSame ? [a compare:b] : order;
        }];
    }
    return slots;
}

@implementation SauceVisibilitySnapshot
- (instancetype)initWithSwitches:(NSDictionary<NSString *, NSNumber *> *)switches
                  relatedBundles:(NSDictionary<NSString *, NSArray<NSString *> *> *)relatedBundles {
    self = [super init];
    if (self) {
        _switches = [switches copy];
        _relatedBundles = [relatedBundles copy];
    }
    return self;
}
@end

@implementation SaucePreferences

// MenuBarAgent uses the executable name for a locally signed app. Keep
// Sauce's launch button and every non-meter key out of these edits.
static NSString *statKey(NSDictionary *table, NSString *stat) {
    NSString *suffix = [@"::Sauce.Stats." stringByAppendingString:stat];
    NSString *bundle = [@"status:local.sauce.menubar" stringByAppendingString:suffix];
    NSString *local = [@"status:Sauce" stringByAppendingString:suffix];
    return table[bundle] && !table[local] ? bundle : local;
}

static NSArray<NSString *> *statNames(void) {
    return @[@"cpu", @"gpu", @"memory", @"disk", @"network", @"battery", @"power", @"group"];
}

- (nullable NSDictionary *)orderTable {
    id table = readValue(self.orderDomain, positionsKey);
    return [table isKindOfClass:NSDictionary.class] ? table : nil;
}

- (NSDictionary *)statPositionsFromOrderTable:(nullable NSDictionary *)table {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (![table isKindOfClass:NSDictionary.class]) return result;
    for (NSString *name in statNames()) {
        NSNumber *value = table[statKey(table, name)];
        if ([value isKindOfClass:NSNumber.class] && !flag(value) &&
            isfinite(value.doubleValue) && value.doubleValue >= 0) result[name] = value;
    }
    return result;
}

- (NSDictionary *)statPositions {
    return [self statPositionsFromOrderTable:[self orderTable]];
}

- (BOOL)applyStatPositions:(NSDictionary<NSString *, NSNumber *> *)positions {
    if (!positions.count) return YES;
    NSDictionary *table = readValue(self.orderDomain, positionsKey);
    if (![table isKindOfClass:NSDictionary.class]) return NO;
    NSMutableDictionary *edited = table.mutableCopy;
    for (NSString *name in positions) {
        NSNumber *value = positions[name];
        if (![statNames() containsObject:name] || ![value isKindOfClass:NSNumber.class] ||
            flag(value) || !isfinite(value.doubleValue) || value.doubleValue < 0) return NO;
        edited[statKey(table, name)] = value;
    }
    return replaceValue(self.orderDomain, positionsKey, table, edited);
}

- (nullable SauceVisibilitySnapshot *)visibilitySnapshot {
    NSMutableDictionary *indices = [NSMutableDictionary dictionary];
    NSArray *rows = decode(readValue(self.visibilityDomain, visibilityKey), indices);
    if (!rows) return nil;
    NSMutableDictionary *switches = [NSMutableDictionary dictionaryWithCapacity:indices.count];
    NSMutableDictionary *owners = [NSMutableDictionary dictionary];
    for (NSString *name in indices) {
        NSDictionary *record = rows[[indices[name] unsignedIntegerValue]];
        switches[name] = record[@"isAllowed"];
        id locations = record[@"menuItemLocations"];
        if (![locations isKindOfClass:NSArray.class]) continue;
        NSMutableOrderedSet *bundles = [NSMutableOrderedSet orderedSet];
        for (id key in locations) {
            NSString *bundle = bundleID(key);
            if (bundle && ![bundle isEqual:name]) [bundles addObject:bundle];
        }
        if (bundles.count) owners[name] = bundles.array;
    }
    return [[SauceVisibilitySnapshot alloc] initWithSwitches:switches relatedBundles:owners];
}

- (NSDictionary *)relatedBundles {
    return [self visibilitySnapshot].relatedBundles ?: @{};
}

- (NSDictionary *)switches {
    return [self visibilitySnapshot].switches;
}

- (BOOL)applySwitches:(NSDictionary<NSString *, NSNumber *> *)edits {
    if (!edits.count) return YES;
    NSData *data = readValue(self.visibilityDomain, visibilityKey);
    NSMutableDictionary *indices = [NSMutableDictionary dictionary];
    NSMutableArray *rows = [decode(data, indices) mutableCopy];
    if (!rows) return NO;
    BOOL changed = NO;
    for (NSString *name in edits) {
        if (!indices[name] || !flag(edits[name])) return NO;
        NSUInteger index = [indices[name] unsignedIntegerValue];
        NSMutableDictionary *record = [rows[index] mutableCopy];
        if ([record[@"isAllowed"] isEqual:edits[name]]) continue;
        record[@"isAllowed"] = edits[name];
        rows[index] = record;
        changed = YES;
    }
    if (!changed) return YES;
    NSData *result = [NSPropertyListSerialization dataWithPropertyList:rows
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    return replaceValue(self.visibilityDomain, visibilityKey, data, result);
}

- (nullable NSDictionary *)positionsFromOrderTable:(nullable NSDictionary *)table {
    NSDictionary *slots = slotsByApp(table, self.owners);
    if (!slots) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithCapacity:slots.count];
    for (NSString *owner in slots) result[owner] = table[[slots[owner] firstObject]];
    return result;
}

- (NSDictionary *)positions {
    return [self positionsFromOrderTable:[self orderTable]];
}

// Keep each app's items together. Reuse the existing distances from the
// right edge, separating ties only when they would make the order ambiguous.
// Apps without a native slot get a local position, never a guessed plist key.
- (NSDictionary *)placeMenu:(NSArray<NSString *> *)menu meters:(NSDictionary *)meters grouped:(BOOL)grouped {
    NSDictionary *table = readValue(self.orderDomain, positionsKey);
    NSDictionary *slots = slotsByApp(table, self.owners);
    if (!slots || [NSSet setWithArray:menu].count != menu.count) return nil;
    NSMutableDictionary *edited = table.mutableCopy;
    NSMutableDictionary *positions = [NSMutableDictionary dictionary];
    // A stat-only move must not regroup the interleaved status items of
    // other apps. Permute native keys only when their order actually changes.
    double previous = INFINITY;
    BOOL reorder = NO;
    NSMutableArray *keys = [NSMutableArray array];
    for (NSString *owner in menu) {
        if (!slots[owner]) continue;
        double value = [table[[slots[owner] firstObject]] doubleValue];
        if (value >= previous) reorder = YES;
        previous = value;
        [keys addObjectsFromArray:slots[owner]];
    }
    if (reorder || (previous == 0 && !slots[menu.lastObject])) {
        NSArray *values = [[table objectsForKeys:keys notFoundMarker:NSNull.null] sortedArrayUsingSelector:@selector(compare:)];
        previous = -1;
        for (NSUInteger i = 0; i < keys.count; i++) {
            double value = [values[i] doubleValue];
            if (value <= previous) value = previous + 1;
            if (value == 0 && !slots[menu.lastObject]) value = 2;
            edited[keys[keys.count - i - 1]] = @(value);
            previous = value;
        }
    }
    for (NSString *owner in menu) {
        if (slots[owner]) positions[owner] = edited[[slots[owner] firstObject]];
    }
    for (NSUInteger i = 0; i < menu.count;) {
        if (slots[menu[i]]) { i++; continue; }
        NSUInteger start = i;
        while (i < menu.count && !slots[menu[i]]) i++;
        NSUInteger count = i - start;
        double right = i < menu.count ? [positions[menu[i]] doubleValue] : 0;
        double left = start ? [edited[[slots[menu[start - 1]] lastObject]] doubleValue] : right + (count + 1) * 64;
        if (start && left <= right) left = [positions[menu[start - 1]] doubleValue];
        double gap = (left - right) / (count + 1);
        for (NSUInteger n = 0; n < count; n++) {
            NSString *key = menu[start + n];
            double value = right + (count - n) * gap;
            if (i == menu.count && n == count - 1) value = fmin(1, gap);
            positions[key] = @(value);
            if (!meters[key]) continue;
            if (![key hasPrefix:@"meter:"]) return nil;
            NSString *name = [key substringFromIndex:@"meter:".length];
            if (![statNames() containsObject:name]) return nil;
            edited[statKey(table, name)] = @(value);
        }
    }
    if (grouped) {
        NSUInteger first = NSNotFound, last = 0, count = 0;
        for (NSUInteger i = 0; i < menu.count; i++) {
            if (!meters[menu[i]]) continue;
            if (!count) first = i;
            count++;
            last = i;
        }
        if (count > 1 && last - first + 1 == count) {
            edited[statKey(table, @"group")] = @(([positions[menu[first]] doubleValue] +
                                                  [positions[menu[last]] doubleValue]) / 2);
        }
    }
    return replaceValue(self.orderDomain, positionsKey, table, edited) ? positions : nil;
}

- (BOOL)applyOrder:(NSArray<NSString *> *)bundles {
    NSDictionary *slots = self.positions;
    if (bundles.count < 2) return NO;
    for (NSString *name in bundles) if (!slots[name]) return NO;
    return [self placeMenu:bundles meters:@{} grouped:NO] != nil;
}
@end
