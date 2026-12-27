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

        NSString *battery = @"meter:battery", *power = @"meter:power";
        NSString *batteryKey = @"status:Sauce::Sauce.Stats.battery";
        NSString *powerKey = @"status:Sauce::Sauce.Stats.power";
        NSString *sauce = @"status:Sauce::Sauce";
        NSMutableDictionary *bar = slots.mutableCopy;
        bar[sauce] = @76;
        bar[powerKey] = @225;
        bar[batteryKey] = @205;
        prefs.orderDomain = [directory URLByAppendingPathComponent:@"stat-order"];
        positions = [prefs.orderDomain URLByAppendingPathExtension:@"plist"];
        assert(([@{@"TrailingItemPreferredPositions":bar} writeToURL:positions error:nil]));
        assert(![prefs applyStatPositions:@{@"bad-key":@23}]);
        assert(![prefs applyStatPositions:@{@"cpu":@(-4)}]);
        NSDictionary *originalVisibility = readPlist(visibility);
        // Restore turns external apps back on but retains the prior user's
        // saved rows. Begin this independent layout with a fresh domain.
        [again removePersistentDomainForName:suite];
        restart = [[SauceManager alloc] initWithPreferences:prefs defaults:again];
        restart.meters = @{battery:@205, power:@225};
        assert([restart refresh]);
        assert(([restart.layout[@"menu"] isEqual:@[power,battery,a,b]]));
        assert([restart moveApp:battery to:@"menu" before:@""]);
        assert(([restart.layout[@"menu"] isEqual:@[power,a,b,battery]]));
        assert([restart moveApp:power to:@"menu" before:b]);
        assert(([restart.layout[@"menu"] isEqual:@[a,power,b,battery]]));
        assert([restart moveApp:power to:@"menu" before:a]);
        NSDictionary *ordered = readPlist(positions)[@"TrailingItemPreferredPositions"];
        assert([ordered[powerKey] doubleValue] > [ordered[a1] doubleValue]);
        assert([ordered[batteryKey] doubleValue] < [ordered[b1] doubleValue]);
        for (NSString *key in bar) {
            if (![key isEqual:batteryKey] && ![key isEqual:powerKey]) assert([bar[key] isEqual:ordered[key]]);
        }
        assert([restart moveApp:power to:@"second" before:@""]);
        assert([restart moveApp:battery to:@"hidden" before:@""]);
        assert([restart restore]);
        SauceManager *fresh = [[SauceManager alloc] initWithPreferences:prefs defaults:again];
        fresh.meters = restart.meters;
        assert([fresh resume]);
        assert(([fresh.layout[@"second"] isEqual:@[power]]));
        assert([fresh.layout[@"hidden"] containsObject:battery]);
        assert([fresh moveApp:power to:@"menu" before:a]);
        assert([fresh moveApp:battery to:@"menu" before:@""]);
        assert(([fresh.layout[@"menu"] isEqual:@[power,a,b,battery]]));
        assert([fresh restore] && [readPlist(visibility) isEqual:originalVisibility]);
        // C has no saved status key yet, but it can return to the menu and
        // serve as a drop target. Its placement must survive a relaunch.
        assert([fresh moveApp:c to:@"menu" before:a]);
        assert(([fresh.layout[@"menu"] isEqual:@[power,c,a,b,battery]]));
        assert([fresh moveApp:b to:@"menu" before:c]);
        assert(([fresh.layout[@"menu"] isEqual:@[power,b,c,a,battery]]));
        assert([fresh moveApp:c to:@"menu" before:@""]);
        assert(([fresh.layout[@"menu"] isEqual:@[power,b,a,battery,c]]));
        SauceManager *reopened = [[SauceManager alloc] initWithPreferences:prefs defaults:again];
        reopened.meters = fresh.meters;
        assert([reopened resume]);
        assert([reopened.layout[@"menu"] isEqual:fresh.layout[@"menu"]]);
        assert(!prefs.positions[c]);
        puts("Passed moves without saved positions and restart.");

        // A newly registered helper can initially share another item's
        // distance. Resolve the saved move and keep the system keys intact.
        NSString *c1 = @"status:circulation-agent::Item-0";
        NSMutableDictionary *registered = [readPlist(positions)[@"TrailingItemPreferredPositions"] mutableCopy];
        registered[c1] = registered[a1];
        prefs.orderDomain = [directory URLByAppendingPathComponent:@"registered"];
        positions = [prefs.orderDomain URLByAppendingPathExtension:@"plist"];
        assert(([@{@"TrailingItemPreferredPositions":registered} writeToURL:positions error:nil]));
        prefs.owners = @{@"circulation-agent":c};
        assert([reopened refresh] && [reopened refresh]);
        assert([reopened.layout[@"menu"] isEqual:fresh.layout[@"menu"]]);
        assert([prefs.positions[c] doubleValue] < [prefs.statPositions[@"battery"] doubleValue]);
        assert([reopened moveApp:c to:@"menu" before:b]);
        assert([prefs.positions[c] doubleValue] > [prefs.positions[b] doubleValue]);
        NSDictionary *written = readPlist(positions)[@"TrailingItemPreferredPositions"];
        assert([written[c1] isEqual:prefs.positions[c]]);
        assert([written[sauce] isEqual:bar[sauce]]);
        assert([written[@"module:clock"] isEqual:bar[@"module:clock"]]);
        assert(written.count == registered.count);
        puts("Passed executable aliases, duplicate distances and deferred placement after registration.");

        NSDictionary *overlap = @{a1:@130, a2:@30, b1:@40, batteryKey:@10};
        prefs.orderDomain = [directory URLByAppendingPathComponent:@"overlap"];
        positions = [prefs.orderDomain URLByAppendingPathExtension:@"plist"];
        assert(([@{@"TrailingItemPreferredPositions":overlap} writeToURL:positions error:nil]));
        assert(([prefs placeMenu:@[a,battery,b] meters:@{battery:@10} grouped:NO]));
        NSDictionary *interleaved = readPlist(positions)[@"TrailingItemPreferredPositions"];
        for (NSString *key in @[a1, a2, b1]) assert([interleaved[key] isEqual:overlap[key]]);
        assert([interleaved[batteryKey] doubleValue] > 40 && [interleaved[batteryKey] doubleValue] < 130);
        puts("Passed stat movement across interleaved native items.");
        puts("Passed meter placement on both ends, between apps, second bar, hidden, restart and app switch isolation.");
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
