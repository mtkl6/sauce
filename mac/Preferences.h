#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SauceVisibilitySnapshot : NSObject
@property(nonatomic, readonly, copy) NSDictionary<NSString *, NSNumber *> *switches;
@property(nonatomic, readonly, copy) NSDictionary<NSString *, NSArray<NSString *> *> *relatedBundles;
@end

// Both domains are URLs without the .plist extension. A missing grant
// disables just that operation. No access to other preferences is needed.
@interface SaucePreferences : NSObject
@property(nonatomic, copy, nullable) NSURL *visibilityDomain;
@property(nonatomic, copy, nullable) NSURL *orderDomain;
- (nullable SauceVisibilitySnapshot *)visibilitySnapshot;
- (nullable NSDictionary<NSString *, NSNumber *> *)switches;
- (NSDictionary<NSString *, NSArray<NSString *> *> *)relatedBundles;
- (BOOL)applySwitches:(NSDictionary<NSString *, NSNumber *> *)edits;
// Unambiguous executable and helper names mapped to their owning bundle.
@property(nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *owners;
- (nullable NSDictionary *)orderTable;
- (nullable NSDictionary<NSString *, NSNumber *> *)positions;
- (nullable NSDictionary<NSString *, NSNumber *> *)positionsFromOrderTable:(nullable NSDictionary *)table;
- (nullable NSDictionary<NSString *, NSNumber *> *)placeMenu:(NSArray<NSString *> *)menu
                                                     meters:(NSDictionary<NSString *, NSNumber *> *)meters
                                                    grouped:(BOOL)grouped;
- (BOOL)applyOrder:(NSArray<NSString *> *)bundles;
- (NSDictionary<NSString *, NSNumber *> *)statPositions;
- (NSDictionary<NSString *, NSNumber *> *)statPositionsFromOrderTable:(nullable NSDictionary *)table;
- (BOOL)applyStatPositions:(NSDictionary<NSString *, NSNumber *> *)positions;
@end

NS_ASSUME_NONNULL_END
