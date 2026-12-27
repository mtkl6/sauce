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
// Unambiguous executable and helper names mapped to their owning bundle.
@property(nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *owners;
- (nullable NSDictionary<NSString *, NSNumber *> *)positions;
- (nullable NSDictionary<NSString *, NSNumber *> *)placeMenu:(NSArray<NSString *> *)menu
                                                     meters:(NSDictionary<NSString *, NSNumber *> *)meters
                                                    grouped:(BOOL)grouped;
- (BOOL)applyOrder:(NSArray<NSString *> *)bundles;
- (NSDictionary<NSString *, NSNumber *> *)statPositions;
- (BOOL)applyStatPositions:(NSDictionary<NSString *, NSNumber *> *)positions;
@end

NS_ASSUME_NONNULL_END
