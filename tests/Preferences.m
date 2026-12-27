#import "Manager.h"
#import "sauce.h"
#import <assert.h>

static NSData *binary(id object) {
    return [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0
                                                    options:0 error:nil];
}

static NSDictionary *readPlist(NSURL *url) {
    return [NSDictionary dictionaryWithContentsOfURL:url error:nil];
}

static NSDictionary *request(NSArray *apps, NSString *item, NSString *section, NSString *before) {
    NSDictionary *edit = @{@"apps":apps, @"item":item, @"second":@[], @"hidden":@[],
                            @"destination":section, @"before":before};
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:edit options:0 error:nil];
    uint64_t count = sauce_layout(encoded.bytes, encoded.length, NULL, 0);
    assert(blood_last_trap_code() == 0 && count > 0);
    NSMutableData *out = [NSMutableData dataWithLength:count];
    assert(sauce_layout(encoded.bytes, encoded.length, out.mutableBytes, count) == count);
    assert(blood_last_trap_code() == 0);
    return [NSJSONSerialization JSONObjectWithData:out options:0 error:nil];
}

static void exercise(NSURL *directory) {
    SaucePreferences *prefs = [SaucePreferences new];
    assert(!prefs.switches && !prefs.positions);
    prefs.visibilityDomain = [directory URLByAppendingPathComponent:@"switches"];
    prefs.orderDomain = [directory URLByAppendingPathComponent:@"order"];
    NSURL *visibility = [prefs.visibilityDomain URLByAppendingPathExtension:@"plist"];
    NSURL *positions = [prefs.orderDomain URLByAppendingPathExtension:@"plist"];

    NSString *a = @"org.example.A", *b = @"org.example.B", *c = @"org.example.C";
    NSArray *rows = @[
        @{@"bundle":@{@"_0":a}}, @{@"isAllowed":@YES, @"version":@42},
        @{@"bundle":@{@"_0":b}}, @{@"isAllowed":@YES},
        @{@"bundle":@{@"_0":c}}, @{@"isAllowed":@NO},
        @{@"bundle":@{@"_0":@"com.apple.controlcenter"}}, @{@"isAllowed":@YES},
        @{@"path":@{@"_0":@"/unknown"}}, @{@"isAllowed":@YES}
    ];
    NSDictionary *start = @{@"trackedApplications":binary(rows), @"untouched":@"value"};
    assert([start writeToURL:visibility error:nil]);
    assert(([prefs.switches isEqual:@{a:@YES, b:@YES, c:@NO}]));
    assert((![prefs applySwitches:@{a:@NO, @"missing":@YES}]));
    assert(![prefs applySwitches:@{@"com.apple.controlcenter":@NO}]);
    assert([readPlist(visibility) isEqual:start]);

    NSArray *apps = @[@{@"id":a, @"allowed":@YES}, @{@"id":b, @"allowed":@YES},
                      @{@"id":c, @"allowed":@NO}];
    NSDictionary *result = request(apps, b, @"second", @"");
    assert([result[@"second"] isEqual:@[b]] && [result[@"hidden"] isEqual:@[c]]);
    assert([prefs applySwitches:@{b:@NO}]);
    assert(![prefs.switches[b] boolValue]);
    assert([readPlist(visibility)[@"untouched"] isEqual:@"value"]);
    assert([prefs applySwitches:@{b:@YES}]);
    NSData *stored = readPlist(visibility)[@"trackedApplications"];
    assert([[NSPropertyListSerialization propertyListWithData:stored options:0 format:nil error:nil] isEqual:rows]);

    NSString *a1 = @"status:org.example.A::one", *a2 = @"status:org.example.A::two";
    NSString *b1 = @"status:org.example.B::bt";
    NSDictionary *slots = @{a1:@128, a2:@100, b1:@40, @"module:clock":@10};
    assert(([@{@"TrailingItemPreferredPositions":slots} writeToURL:positions error:nil]));
    assert(([prefs.positions isEqual:@{a:@128,b:@40}]));
    assert((![prefs applyOrder:@[a,@"missing"]]));
    assert((![prefs applyOrder:@[b,b]]));
    NSDictionary *sorted = request(apps, b, @"menu", a);
    assert([prefs applyOrder:sorted[@"menu"]]);
    NSDictionary *after = readPlist(positions)[@"TrailingItemPreferredPositions"];
    assert(([after isEqual:@{b1:@128, a1:@100, a2:@40, @"module:clock":@10}]));
    assert(([prefs applyOrder:@[a,b]]));
    assert([readPlist(positions)[@"TrailingItemPreferredPositions"] isEqual:slots]);
    puts("Passed native layout, visibility and order round trips in temporary domains.");

    NSString *suite = [directory URLByAppendingPathComponent:@"state"].path;
    NSUserDefaults *settings = [[NSUserDefaults alloc] initWithSuiteName:suite];
    @try {
        SauceManager *manager = [[SauceManager alloc] initWithPreferences:prefs defaults:settings];
        assert([manager resume]);
        assert(([manager.layout[@"menu"] isEqual:@[a,b]]));
        assert([manager moveApp:b to:@"menu" before:a]);
        assert(([manager.layout[@"menu"] isEqual:@[b,a]]));
        assert([manager moveApp:a to:@"second" before:@""]);
        assert([manager moveApp:a to:@"menu" before:b]);
        assert(([manager.layout[@"menu"] isEqual:@[a,b]]));
        assert([manager moveApp:a to:@"second" before:@""]);
        assert([manager moveApp:b to:@"second" before:a]);
        assert(([manager.layout[@"second"] isEqual:@[b,a]]));
        assert([manager moveApp:a to:@"hidden" before:@""]);
        assert([manager.layout[@"second"] isEqual:@[b]]);
        assert([manager.layout[@"menu"] count] == 0);
        assert(([prefs.switches isEqual:@{a:@NO,b:@NO,c:@NO}]));
        assert(![manager moveApp:b to:@"second" before:@"missing"]);
        assert([manager restore]);
        assert(([prefs.switches isEqual:@{a:@YES,b:@YES,c:@NO}]));

        NSUserDefaults *again = [[NSUserDefaults alloc] initWithSuiteName:suite];
        SauceManager *next = [[SauceManager alloc] initWithPreferences:prefs defaults:again];
        assert([next resume]);
        assert([next.layout[@"second"] isEqual:@[b]]);
        assert(([next.layout[@"hidden"] isEqual:@[a,c]]));
        assert(([prefs.switches isEqual:@{a:@NO,b:@NO,c:@NO}]));
        assert([next moveApp:b to:@"menu" before:@""]);
        assert([next moveApp:c to:@"second" before:@""]);
        assert(([prefs.switches isEqual:@{a:@NO,b:@YES,c:@NO}]));
        SauceManager *restart = [[SauceManager alloc] initWithPreferences:prefs defaults:again];
        assert([restart resume]);
        assert([restart restore]);
        assert(([prefs.switches isEqual:@{a:@YES,b:@YES,c:@NO}]));
        puts("Passed placement changes, relaunch, interrupted session and restore.");
    } @finally {
        [settings removePersistentDomainForName:suite];
    }
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fs = NSFileManager.defaultManager;
        NSURL *temp = [fs.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([fs createDirectoryAtURL:temp withIntermediateDirectories:NO attributes:nil error:nil]);
        @try { exercise(temp); }
        @finally { [fs removeItemAtURL:temp error:nil]; }
    }
}
