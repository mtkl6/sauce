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
    return CFPreferencesSynchronize((__bridge CFStringRef)domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        && [readValue(url, key) isEqual:revised];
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
static NSDictionary *slotsByApp(NSDictionary *table) {
    if (![table isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *slots = [NSMutableDictionary dictionary];
    for (NSString *key in table) {
        if (![key hasPrefix:@"status:"]) continue;
        NSRange delimiter = [key rangeOfString:@"::" options:0 range:NSMakeRange(7, key.length - 7)];
        if (delimiter.location == NSNotFound || delimiter.location <= 7) continue;
        NSString *owner = [key substringWithRange:NSMakeRange(7, delimiter.location - 7)];
        if ([owner hasPrefix:@"com.apple."] || [owner isEqual:NSBundle.mainBundle.bundleIdentifier]) continue;
        NSNumber *number = table[key];
        if (![number isKindOfClass:NSNumber.class] || flag(number) ||
            !isfinite(number.doubleValue) || number.doubleValue < 0) continue;
        if (!slots[owner]) slots[owner] = [NSMutableArray array];
        [slots[owner] addObject:key];
    }
    for (NSMutableArray *keys in slots.allValues) {
        [keys sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [table[b] compare:table[a]];
        }];
    }
    return slots;
}

@implementation SaucePreferences
- (NSDictionary *)relatedBundles {
    NSMutableDictionary *indices = [NSMutableDictionary dictionary];
    NSArray *rows = decode(readValue(self.visibilityDomain, visibilityKey), indices);
    NSMutableDictionary *owners = [NSMutableDictionary dictionary];
    for (NSString *name in indices) {
        id locations = rows[[indices[name] unsignedIntegerValue]][@"menuItemLocations"];
        if (![locations isKindOfClass:NSArray.class]) continue;
        NSMutableOrderedSet *bundles = [NSMutableOrderedSet orderedSet];
        for (id key in locations) {
            NSString *bundle = bundleID(key);
            if (bundle && ![bundle isEqual:name]) [bundles addObject:bundle];
        }
        if (bundles.count) owners[name] = bundles.array;
    }
    return owners;
}

- (NSDictionary *)switches {
    NSMutableDictionary *indices = [NSMutableDictionary dictionary];
    NSArray *rows = decode(readValue(self.visibilityDomain, visibilityKey), indices);
    if (!rows) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *name in indices) {
        result[name] = rows[[indices[name] unsignedIntegerValue]][@"isAllowed"];
    }
    return result;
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

- (NSDictionary *)positions {
    NSDictionary *table = readValue(self.orderDomain, positionsKey);
    NSDictionary *slots = slotsByApp(table);
    if (!slots) return nil;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *owner in slots) result[owner] = table[[slots[owner] firstObject]];
    return result;
}

- (BOOL)applyOrder:(NSArray<NSString *> *)bundles {
    NSDictionary *table = readValue(self.orderDomain, positionsKey);
    NSDictionary *slots = slotsByApp(table);
    if (!slots || bundles.count < 2 || [NSSet setWithArray:bundles].count != bundles.count) return NO;
    NSMutableArray *keys = [NSMutableArray array];
    for (NSString *owner in bundles) {
        if (!slots[owner]) return NO;
        [keys addObjectsFromArray:slots[owner]];
    }
    // macOS measures the distance from the right edge. Permuting only
    // existing positions preserves every app outside this operation.
    NSArray *values = [[table objectsForKeys:keys notFoundMarker:NSNull.null]
        sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
            return [b compare:a];
        }];
    if ([NSSet setWithArray:values].count != keys.count) return NO;
    NSMutableDictionary *updated = [table mutableCopy];
    for (NSUInteger i = 0; i < keys.count; ++i) updated[keys[i]] = values[i];
    return replaceValue(self.orderDomain, positionsKey, table, updated);
}
@end
