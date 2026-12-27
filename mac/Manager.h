#import "Preferences.h"
#import "sauce.h"

NS_ASSUME_NONNULL_BEGIN

// Call on one serial queue. Only explicit assignments belong to Sauce.
// The remaining apps follow the current macOS switches.
@interface SauceManager : NSObject
- (instancetype)initWithPreferences:(SaucePreferences *)preferences defaults:(NSUserDefaults *)defaults;
@property(nonatomic, readonly, nullable) NSDictionary<NSString *, NSArray<NSString *> *> *layout;
- (BOOL)refresh;
- (BOOL)resume;
- (BOOL)restore;
- (BOOL)moveApp:(NSString *)app to:(NSString *)section before:(NSString *)anchor;
@end

NS_ASSUME_NONNULL_END
