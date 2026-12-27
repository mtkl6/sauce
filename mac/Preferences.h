#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Both domains are URLs without the .plist extension. A missing grant
// disables just that operation. No access to other preferences is needed.
@interface SaucePreferences : NSObject
@property(nonatomic, copy, nullable) NSURL *visibilityDomain;
@property(nonatomic, copy, nullable) NSURL *orderDomain;
- (nullable NSDictionary<NSString *, NSNumber *> *)switches;
- (NSDictionary<NSString *, NSArray<NSString *> *> *)relatedBundles;
- (BOOL)applySwitches:(NSDictionary<NSString *, NSNumber *> *)edits;
- (nullable NSDictionary<NSString *, NSNumber *> *)positions;
- (BOOL)applyOrder:(NSArray<NSString *> *)bundles;
@end

NS_ASSUME_NONNULL_END
