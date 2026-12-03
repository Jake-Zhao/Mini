#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Must be called on main, after the user acknowledges the displayed policy.
BOOL MiniAMapEnable(NSString *key);
void MiniAMapRevoke(void);

@interface MiniAMapPlace : NSObject
@property (nonatomic, readonly) NSString *poiID;
@property (nonatomic, readonly) NSString *name;
@property (nonatomic, readonly) NSString *address;
@property (nonatomic, readonly) double latitude;
@property (nonatomic, readonly) double longitude;
@end

/// One Search API instance and one request identity per operation; completion on main.
@interface MiniAMapSearchTask : NSObject
- (void)runQuery:(NSString *)query city:(NSString *)city
       completion:(void (^ NS_SWIFT_MAIN_ACTOR)(NSArray<MiniAMapPlace *> *_Nullable))completion
    NS_SWIFT_NAME(run(query:city:completion:));
- (void)cancel;
@end

typedef NS_ENUM(NSInteger, MiniAMapSignal) {
    MiniAMapSignalStarted,
    MiniAMapSignalGuidanceUnavailable,
    MiniAMapSignalRouteChanged,
    MiniAMapSignalArrived,
    MiniAMapSignalRouteFailed,
    MiniAMapSignalNavigationFailed,
    MiniAMapSignalLocationDenied,
};

@interface MiniAMapCamera : NSObject
@property (nonatomic, readonly) NSInteger kind;
@property (nonatomic, readonly) NSInteger limitKph;
@property (nonatomic, readonly) NSInteger remainingMeters;
@property (nonatomic, readonly) double latitude;
@property (nonatomic, readonly) double longitude;
@end

typedef NS_ENUM(NSInteger, MiniAMapPacketKind) {
    MiniAMapPacketKindFrame,
    MiniAMapPacketKindMatchedFix,
    MiniAMapPacketKindLocationUnavailable,
    MiniAMapPacketKindLanes,
    MiniAMapPacketKindHideLanes,
    MiniAMapPacketKindRoadLimit,
    MiniAMapPacketKindCameras,
};

@interface MiniAMapPacket : NSObject
@property (nonatomic, readonly) MiniAMapPacketKind kind;
@property (nonatomic, readonly) NSInteger segment;
@property (nonatomic, readonly) NSInteger link;
@property (nonatomic, readonly) NSInteger icon;
@property (nonatomic, readonly) NSInteger segmentMeters;
@property (nonatomic, readonly) NSInteger routeMeters;
@property (nonatomic, readonly) NSInteger roadLimitKph;
@property (nonatomic, readonly) NSTimeInterval fixUptime;
@property (nonatomic, readonly, nullable) NSString *laneBackground;
@property (nonatomic, readonly, nullable) NSString *laneSelection;
@property (nonatomic, readonly, nullable) NSArray<MiniAMapCamera *> *cameras;
@end

/// A single navigation manager lifetime. Never rebind an old receiver to a new route.
/// All calls into the adapter and all outgoing closures run on the main thread.
@interface MiniAMapRouteRun : NSObject
- (instancetype)initWithCanStart:(BOOL (^)(void))canStart
                        prepared:(BOOL (^)(NSUInteger, NSArray<NSNumber *> *, NSArray<NSNumber *> *,
                                           NSArray<MiniAMapCamera *> *))prepared
                          notice:(void (^)(MiniAMapSignal))notice
                            data:(void (^)(NSUInteger, MiniAMapPacket *, NSTimeInterval))data
    NS_SWIFT_NAME(init(canStart:prepared:notice:data:));
- (BOOL)calculateToPOIID:(NSString *)poiID NS_SWIFT_NAME(calculate(toPOIID:));
- (BOOL)retire;
@end

NS_ASSUME_NONNULL_END
