#import "AMapBridge.h"
#import <AMapFoundationKit/AMapFoundationKit.h>
#import <AMapNaviKit/AMapNaviDriveManager.h>
#import <AMapNaviKit/AMapNaviDriveDataRepresentable.h>
#import <AMapNaviKit/AMapNaviInfo.h>
#import <AMapNaviKit/AMapNaviLocation.h>
#import <AMapNaviKit/AMapNaviManagerConfig.h>
#import <AMapNaviKit/AMapNaviRoute.h>
#import <AMapNaviKit/MAMapView.h>
#import <AMapSearchKit/AMapSearchKit.h>

static BOOL ApplyPrivacy(AMapPrivacyAgreeStatus status) {
    AMapNaviManagerConfig *navi = [AMapNaviManagerConfig sharedConfig];
    if (!navi) { return NO; }
    [navi updatePrivacyShow:AMapPrivacyShowStatusDidShow privacyInfo:AMapPrivacyInfoStatusDidContain];
    [navi updatePrivacyAgree:status];
    [AMapSearchAPI updatePrivacyShow:AMapPrivacyShowStatusDidShow privacyInfo:AMapPrivacyInfoStatusDidContain];
    [AMapSearchAPI updatePrivacyAgree:status];
    [MAMapView updatePrivacyShow:AMapPrivacyShowStatusDidShow privacyInfo:AMapPrivacyInfoStatusDidContain];
    [MAMapView updatePrivacyAgree:status];
    return YES;
}

BOOL MiniAMapEnable(NSString *key) {
    if (!key.length || !ApplyPrivacy(AMapPrivacyAgreeStatusDidAgree)) { return NO; }
    AMapServices *services = [AMapServices sharedServices];
    if (!services) { MiniAMapRevoke(); return NO; }
    services.enableHTTPS = YES;
    services.apiKey = key;
    [AMapNaviBaseManager setAlcLogConfig:0 recordStorage:NO];
    return YES;
}

void MiniAMapRevoke(void) { ApplyPrivacy(AMapPrivacyAgreeStatusNotAgree); }

@interface MiniAMapPlace ()
- (instancetype)initWithPOI:(AMapPOI *)poi;
@end

@implementation MiniAMapPlace
- (instancetype)initWithPOI:(AMapPOI *)poi {
    if ((self = [super init])) {
        _poiID = [poi.uid copy] ?: @"";
        _name = [poi.name copy] ?: @"";
        _address = [poi.address copy] ?: @"";
        _latitude = poi.location.latitude;
        _longitude = poi.location.longitude;
    }
    return self;
}
@end

@interface MiniAMapSearchTask () <AMapSearchDelegate>
@end

@implementation MiniAMapSearchTask {
    AMapSearchAPI *_search;
    AMapPOIKeywordsSearchRequest *_request;
    void (^_complete)(NSArray<MiniAMapPlace *> *_Nullable);
}
- (void)runQuery:(NSString *)query city:(NSString *)city
       completion:(void (^)(NSArray<MiniAMapPlace *> *_Nullable))completion {
    if (_complete) { completion(nil); return; }
    _search = [[AMapSearchAPI alloc] init];
    if (!_search) { completion(nil); return; }
    _complete = [completion copy];
    _search.timeout = 12;
    _search.delegate = self;
    _request = [[AMapPOIKeywordsSearchRequest alloc] init];
    _request.keywords = query;
    _request.city = city;
    _request.cityLimit = YES;
    _request.page = 1;
    _request.offset = 20;
    [_search AMapPOIKeywordsSearch:_request];

    __weak typeof(self) receiver = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [receiver cancel];
    });
}

- (void)finish:(NSArray<MiniAMapPlace *> *_Nullable)places {
    void (^completion)(NSArray<MiniAMapPlace *> *_Nullable) = _complete;
    _complete = nil;
    _request = nil;
    _search.delegate = nil;
    [_search cancelAllRequests];
    _search = nil;
    if (completion) { completion(places); }
}

- (void)cancel { [self finish:nil]; }

- (void)onPOISearchDone:(AMapPOISearchBaseRequest *)request response:(AMapPOISearchResponse *)response {
    NSMutableArray<MiniAMapPlace *> *places = [NSMutableArray array];
    for (AMapPOI *poi in response.pois) {
        if (poi.uid.length && poi.name.length && poi.location) {
            [places addObject:[[MiniAMapPlace alloc] initWithPOI:poi]];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (request == self->_request) { [self finish:places]; }
    });
}

- (void)AMapSearchRequest:(id)request didFailWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (request == self->_request) { [self finish:nil]; }
    });
}
@end

// Main-thread only. A new generation must never adopt the old singleton. If the SDK
// cannot destroy the old manager, fail closed instead of re-stamping untagged NaviInfo.
static __weak AMapNaviDriveManager *LastRetired;
static BOOL NeedsDestroy;
static BOOL DestroyRetired(void) {
    if (NeedsDestroy && ![AMapNaviDriveManager destroyInstance]) { return NO; }
    NeedsDestroy = NO;
    return YES;
}

@interface MiniAMapCamera ()
- (instancetype)initWithCamera:(AMapNaviCameraInfo *)camera;
@end

@implementation MiniAMapCamera
- (instancetype)initWithCamera:(AMapNaviCameraInfo *)camera {
    if ((self = [super init])) {
        _kind = camera.cameraType;
        _limitKph = camera.cameraSpeed;
        _remainingMeters = camera.distance;
        AMapNaviPoint *point = camera.coordinate;
        _latitude = point.latitude;
        _longitude = point.longitude;
    }
    return self;
}
@end

static NSArray<MiniAMapCamera *> *SnapshotCameras(NSArray<AMapNaviCameraInfo *> *cameras) {
    NSMutableArray<MiniAMapCamera *> *result = [NSMutableArray arrayWithCapacity:cameras.count];
    for (AMapNaviCameraInfo *camera in cameras) {
        [result addObject:[[MiniAMapCamera alloc] initWithCamera:camera]];
    }
    return [result copy];
}

@interface MiniAMapPacket ()
@property (nonatomic) MiniAMapPacketKind kind;
@property (nonatomic) NSInteger segment;
@property (nonatomic) NSInteger link;
@property (nonatomic) NSInteger icon;
@property (nonatomic) NSInteger segmentMeters;
@property (nonatomic) NSInteger routeMeters;
@property (nonatomic) NSInteger roadLimitKph;
@property (nonatomic) NSTimeInterval fixUptime;
@property (nonatomic, copy, nullable) NSString *laneBackground;
@property (nonatomic, copy, nullable) NSString *laneSelection;
@property (nonatomic, copy, nullable) NSArray<MiniAMapCamera *> *cameras;
@end

@implementation MiniAMapPacket
@end

@interface MiniAMapRouteRun () <AMapNaviDriveManagerDelegate, AMapNaviDriveDataRepresentable>
@end

@implementation MiniAMapRouteRun {
    // Synchronize the callback fence: the SDK is not assumed to call us only on main.
    AMapNaviDriveManager *_manager;
    BOOL _sealed;
    BOOL _gpsConfirmed;
    BOOL _unreliableSignal;
    NSUInteger _expectedUID;
    BOOL (^_canStart)(void);
    BOOL (^_prepared)(NSUInteger, NSArray<NSNumber *> *, NSArray<NSNumber *> *, NSArray<MiniAMapCamera *> *);
    void (^_notice)(MiniAMapSignal);
    void (^_data)(NSUInteger, MiniAMapPacket *, NSTimeInterval);
}

- (instancetype)initWithCanStart:(BOOL (^)(void))canStart
                        prepared:(BOOL (^)(NSUInteger, NSArray<NSNumber *> *, NSArray<NSNumber *> *,
                                           NSArray<MiniAMapCamera *> *))prepared
                          notice:(void (^)(MiniAMapSignal))notice
                            data:(void (^)(NSUInteger, MiniAMapPacket *, NSTimeInterval))data {
    if ((self = [super init])) {
        _canStart = [canStart copy];
        _prepared = [prepared copy];
        _notice = [notice copy];
        _data = [data copy];
    }
    return self;
}

- (BOOL)calculateToPOIID:(NSString *)poiID {
    if (!poiID.length || !DestroyRetired()) { return NO; }
    AMapNaviDriveManager *manager = [AMapNaviDriveManager sharedInstance];
    if (!manager || manager == LastRetired || manager.naviMode != AMapNaviModeNone) { return NO; }
    @synchronized (self) {
        if (_sealed || _manager) { return NO; }
        _manager = manager;
    }
    manager.allowsBackgroundLocationUpdates = NO;
    manager.enableExternalLocation = NO;
    manager.isUseInternalTTS = NO;
    manager.screenAlwaysBright = NO;
    [manager setMultipleRouteNaviMode:NO];
    manager.delegate = self;

    AMapNaviPOIInfo *destination = [[AMapNaviPOIInfo alloc] init];
    destination.mid = poiID; // Use only the chosen POI ID; no coordinate or parent fallback.
    __weak typeof(self) receiver = self;
    __weak AMapNaviDriveManager *emitter = manager;
    return [manager independentCalculateDriveRouteWithStartPOIInfo:nil
                                                        endPOIInfo:destination
                                                       wayPOIInfos:nil
                                                   drivingStrategy:AMapNaviDrivingStrategySingleDefault
                                                          callback:^(AMapNaviRouteGroup *group, NSError *error) {
        NSInteger code = error ? error.code : 0;
        AMapNaviRouteGroup *calculated = error ? nil : group;
        dispatch_async(dispatch_get_main_queue(), ^{
            [receiver ready:calculated errorCode:code poiID:poiID from:emitter];
        });
    }];
}

- (BOOL)accepts:(AMapNaviDriveManager *)manager gps:(BOOL)gps {
    @synchronized (self) { return !_sealed && manager && manager == _manager && (!gps || _gpsConfirmed); }
}

- (void)ready:(AMapNaviRouteGroup *)group errorCode:(NSInteger)code poiID:(NSString *)poiID
          from:(AMapNaviDriveManager *)manager {
    if (![self accepts:manager gps:NO]) { return; }
    AMapNaviRoute *route = group.naviRoute;
    if (!route || !route.routeUID || !route.routeSegments.count ||
        (route.endPoi.mid.length && ![route.endPoi.mid isEqualToString:poiID])) {
        BOOL denied = code == AMapNaviCalcRouteStateCLAuthorizationStatusDenied ||
                      code == AMapNaviCalcRouteStateCLAuthorizationReducedAccuracy;
        [self seal:manager notice:denied ? MiniAMapSignalLocationDenied : MiniAMapSignalRouteFailed];
        return;
    }
    if (!_canStart()) { [self seal:manager notice:MiniAMapSignalNavigationFailed]; return; }
    @synchronized (self) {
        if (_sealed || _expectedUID) { return; }
        _expectedUID = route.routeUID;
    }
    NSMutableArray<NSNumber *> *lengths = [NSMutableArray array];
    NSMutableArray<NSNumber *> *links = [NSMutableArray array];
    for (AMapNaviSegment *segment in route.routeSegments) {
        [lengths addObject:@(segment.length)];
        [links addObject:@(segment.links.count)];
    }
    if (!_prepared(route.routeUID, lengths, links, SnapshotCameras(route.routeCameras))) {
        [self seal:manager notice:MiniAMapSignalRouteFailed];
        return;
    }
    [manager addDataRepresentative:self];
    if ([self accepts:manager gps:NO] && ![manager startGPSNavi:group]) {
        [self seal:manager notice:MiniAMapSignalNavigationFailed];
    }
}

- (BOOL)retire {
    AMapNaviDriveManager *manager;
    @synchronized (self) {
        _sealed = YES;
        manager = _manager;
        _manager = nil;
    }
    if (!manager) { return YES; }
    manager.delegate = nil;
    [manager removeDataRepresentative:self];
    BOOL wasNavigating = manager.naviMode != AMapNaviModeNone;
    BOOL stopped = [manager stopNavi];
    LastRetired = manager;
    NeedsDestroy = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ DestroyRetired(); });
    return stopped || !wasNavigating;
}

- (void)seal:(AMapNaviDriveManager *)manager notice:(MiniAMapSignal)signal {
    @synchronized (self) {
        if (![self accepts:manager gps:NO]) { return; }
        // Set the fence at SDK ingress, not when the main thread eventually handles it.
        _sealed = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ self->_notice(signal); });
}

- (void)driveManager:(AMapNaviDriveManager *)manager didStartNavi:(AMapNaviMode)mode {
    @synchronized (self) {
        if (![self accepts:manager gps:NO] || !_expectedUID || _gpsConfirmed || mode != AMapNaviModeGPS) { return; }
        _gpsConfirmed = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self accepts:manager gps:YES]) { self->_notice(MiniAMapSignalStarted); }
        });
    }
}

- (void)send:(MiniAMapPacket *)packet from:(AMapNaviDriveManager *)manager {
    @synchronized (self) {
        if (![self accepts:manager gps:YES]) { return; }
        NSUInteger uid = manager.naviRoute.routeUID;
        if (uid && uid != _expectedUID) {
            [self seal:manager notice:MiniAMapSignalRouteChanged];
            return;
        }
        if (_unreliableSignal && packet.kind == MiniAMapPacketKindMatchedFix) {
            packet.kind = MiniAMapPacketKindLocationUnavailable;
        }
        NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
        // Enqueue inside the ingress fence. Recheck identity after scheduling on main.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self accepts:manager gps:YES]) { return; }
            NSUInteger currentUID = manager.naviRoute.routeUID;
            if (currentUID && currentUID != self->_expectedUID) {
                [self seal:manager notice:MiniAMapSignalRouteChanged];
            } else if (uid && currentUID == uid && manager.naviMode == AMapNaviModeGPS) {
                self->_data(uid, packet, uptime);
            } else {
                self->_notice(MiniAMapSignalGuidanceUnavailable);
            }
        });
    }
}

- (void)driveManager:(AMapNaviDriveManager *)manager updateNaviInfo:(AMapNaviInfo *)info {
    MiniAMapPacket *packet = [MiniAMapPacket new];
    packet.kind = info && info.naviMode == AMapNaviModeGPS ? MiniAMapPacketKindFrame : MiniAMapPacketKindLocationUnavailable;
    // Turn and segment distance are taken from the same callback. Total distance is for camera expiry only.
    packet.segment = info.currentSegmentIndex;
    packet.link = info.currentLinkIndex;
    packet.icon = info.iconType;
    packet.segmentMeters = info.segmentRemainDistance;
    packet.routeMeters = info.routeRemainDistance;
    [self send:packet from:manager];
}

- (void)driveManager:(AMapNaviDriveManager *)manager updateNaviLocation:(AMapNaviLocation *)location {
    MiniAMapPacket *packet = [MiniAMapPacket new];
    NSTimeInterval age = -[location.timestamp timeIntervalSinceNow];
    AMapNaviPoint *point = location.coordinate;
    BOOL validPoint = point && fabs(point.latitude) <= 90 && fabs(point.longitude) <= 180 &&
                      (point.latitude != 0 || point.longitude != 0);
    BOOL valid = location.isMatchNaviPath && !location.isNetworkNavi && validPoint && location.timestamp &&
                 location.accuracy > 0 && location.accuracy <= 65 && age >= -0.5 && age <= 3;
    packet.kind = valid ? MiniAMapPacketKindMatchedFix : MiniAMapPacketKindLocationUnavailable;
    packet.segment = location.currentSegmentIndex;
    packet.link = location.currentLinkIndex;
    packet.fixUptime = NSProcessInfo.processInfo.systemUptime - fmax(0, age);
    [self send:packet from:manager];
}

- (void)driveManager:(AMapNaviDriveManager *)manager updateGPSSignalStrength:(AMapNaviGPSSignalStrength)strength {
    @synchronized (self) {
        if (![self accepts:manager gps:YES]) { return; }
        _unreliableSignal = strength != AMapNaviGPSSignalStrengthStrong;
        if (!_unreliableSignal) { return; }
        MiniAMapPacket *packet = [MiniAMapPacket new];
        packet.kind = MiniAMapPacketKindLocationUnavailable;
        [self send:packet from:manager];
    }
}

- (void)driveManager:(AMapNaviDriveManager *)manager showLaneBackInfo:(NSString *)background laneSelectInfo:(NSString *)selection {
    MiniAMapPacket *packet = [MiniAMapPacket new];
    packet.kind = MiniAMapPacketKindLanes;
    packet.laneBackground = background;
    packet.laneSelection = selection;
    [self send:packet from:manager];
}

- (void)driveManagerHideLaneInfo:(AMapNaviDriveManager *)manager {
    MiniAMapPacket *packet = [MiniAMapPacket new];
    packet.kind = MiniAMapPacketKindHideLanes;
    [self send:packet from:manager];
}

- (void)driveManager:(AMapNaviDriveManager *)manager onUpdateNaviSpeedLimitSection:(NSInteger)speed {
    MiniAMapPacket *packet = [MiniAMapPacket new];
    packet.kind = MiniAMapPacketKindRoadLimit;
    packet.roadLimitKph = manager ? speed : 0;
    @synchronized (self) {
        [self send:packet from:manager ?: _manager];
    }
}

- (void)driveManager:(AMapNaviDriveManager *)manager updateCameraInfos:(NSArray<AMapNaviCameraInfo *> *)cameraInfos {
    MiniAMapPacket *packet = [MiniAMapPacket new];
    packet.kind = MiniAMapPacketKindCameras;
    packet.cameras = SnapshotCameras(cameraInfos);
    [self send:packet from:manager];
}

- (void)driveManager:(AMapNaviDriveManager *)manager updateNaviRoute:(AMapNaviRoute *)route {
    @synchronized (self) {
        if (![self accepts:manager gps:YES]) { return; }
        if (!route) {
            MiniAMapPacket *packet = [MiniAMapPacket new];
            packet.kind = MiniAMapPacketKindLocationUnavailable;
            [self send:packet from:manager];
        } else if (route.routeUID != _expectedUID) {
            [self seal:manager notice:MiniAMapSignalRouteChanged];
        }
    }
}

- (void)driveManagerNeedRecalculateRouteForYaw:(AMapNaviDriveManager *)manager {
    [self seal:manager notice:MiniAMapSignalRouteChanged];
}

- (void)driveManagerNeedRecalculateRouteForTrafficJam:(AMapNaviDriveManager *)manager {
    [self seal:manager notice:MiniAMapSignalRouteChanged];
}

- (void)driveManager:(AMapNaviDriveManager *)manager onCalculateRouteSuccessWithType:(AMapNaviRoutePlanType)type {
    if (type != AMapNaviRoutePlanTypeCommon && [self accepts:manager gps:YES]) {
        [self seal:manager notice:MiniAMapSignalRouteChanged];
    }
}

- (void)driveManager:(AMapNaviDriveManager *)manager onCalculateRouteSuccessWithType:(AMapNaviRoutePlanType)type
  calculateRouteResult:(AMapNaviCalculateRouteResult *)result {
    [self driveManager:manager onCalculateRouteSuccessWithType:type];
}

- (void)driveManager:(AMapNaviDriveManager *)manager onCalculateRouteFailure:(NSError *)error
       routePlanType:(AMapNaviRoutePlanType)type {
    if (type != AMapNaviRoutePlanTypeCommon && [self accepts:manager gps:YES]) {
        [self seal:manager notice:MiniAMapSignalRouteChanged];
    }
}

- (void)driveManager:(AMapNaviDriveManager *)manager onCalculateRouteFailure:(NSError *)error
       routePlanType:(AMapNaviRoutePlanType)type calculateRouteResult:(AMapNaviCalculateRouteResult *)result {
    [self driveManager:manager onCalculateRouteFailure:error routePlanType:type];
}

- (void)driveManager:(AMapNaviDriveManager *)manager didStopNavi:(BOOL)stopped {
    if (stopped && [self accepts:manager gps:YES]) { [self seal:manager notice:MiniAMapSignalNavigationFailed]; }
}

- (void)driveManagerOnArrivedDestination:(AMapNaviDriveManager *)manager {
    if ([self accepts:manager gps:YES]) { [self seal:manager notice:MiniAMapSignalArrived]; }
}

- (void)driveManager:(AMapNaviDriveManager *)manager error:(NSError *)error {
    BOOL denied = error.code == AMapNaviErrorNoGPSPermission || error.code == AMapNaviErrorNoFullGPSAccuracyPermission;
    [self seal:manager notice:denied ? MiniAMapSignalLocationDenied : MiniAMapSignalNavigationFailed];
}
@end
