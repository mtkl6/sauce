#import "Preferences.h"
#import "sauce.h"

NS_ASSUME_NONNULL_BEGIN

// Call on one serial queue. Only explicit assignments belong to Sauce.
// The remaining apps follow the current macOS switches.
@interface SauceManager : NSObject
- (instancetype)initWithPreferences:(SaucePreferences *)preferences defaults:(NSUserDefaults *)defaults;
@property(nonatomic, readonly, nullable) NSDictionary<NSString *, NSArray<NSString *> *> *layout;
// Virtual status items participate in the Blood layout, never in the
// per-app visibility switches managed by Control Center.
@property(nonatomic, copy) NSDictionary<NSString *, NSNumber *> *meters;
@property(nonatomic) BOOL groupedMeters;
@property(nonatomic, readonly) BOOL placedMeters;
- (BOOL)refresh;
- (BOOL)refreshWithSwitches:(NSDictionary<NSString *, NSNumber *> *)flags
                  positions:(nullable NSDictionary<NSString *, NSNumber *> *)positions;
- (BOOL)resume;
- (BOOL)resumeWithSwitches:(NSDictionary<NSString *, NSNumber *> *)flags
                 positions:(nullable NSDictionary<NSString *, NSNumber *> *)positions;
- (BOOL)restore;
- (BOOL)moveApp:(NSString *)app to:(NSString *)section before:(NSString *)anchor;
@end

NS_ASSUME_NONNULL_END
