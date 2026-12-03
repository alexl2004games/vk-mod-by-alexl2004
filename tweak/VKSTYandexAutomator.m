#import "VKSTYandexAutomator.h"

NSNotificationName const VKSTYandexAutomatorDidChangeNotification = @"VKSTYandexAutomatorDidChangeNotification";

@interface VKSTYandexSwiftAutomator : NSObject
@property (class, nonatomic, readonly) VKSTYandexSwiftAutomator *shared;
@property (nonatomic, readonly) NSInteger phaseRaw;
@property (nonatomic, copy, readonly) NSString *statusMessage;
@property (nonatomic, readonly) double progress;
@property (nonatomic, copy, readonly, nullable) NSString *activeAlbumName;
@property (nonatomic, strong, readonly, nullable) NSURL *completedPlaylistURL;
@property (nonatomic, readonly) NSInteger completedUploadedCount;
@property (nonatomic, copy, readonly, nullable) NSString *failureReason;
@property (nonatomic, readonly) BOOL isRunning;
- (void)uploadAlbumWithName:(NSString *)name audioFiles:(NSArray<NSURL *> *)audioFiles coverURL:(nullable NSURL *)coverURL;
- (void)cancel;
@end

@implementation VKSTYandexAutomator

+ (instancetype)shared {
    static VKSTYandexAutomator *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[VKSTYandexAutomator alloc] init];
    });
    return inst;
}

- (VKSTYandexPhase)phase {
    return (VKSTYandexPhase)VKSTYandexSwiftAutomator.shared.phaseRaw;
}

- (NSString *)statusMessage {
    return VKSTYandexSwiftAutomator.shared.statusMessage ?: @"";
}

- (double)progress {
    return VKSTYandexSwiftAutomator.shared.progress;
}

- (NSString *)activeAlbumName {
    return VKSTYandexSwiftAutomator.shared.activeAlbumName;
}

- (NSURL *)completedPlaylistURL {
    return VKSTYandexSwiftAutomator.shared.completedPlaylistURL;
}

- (NSInteger)completedUploadedCount {
    return VKSTYandexSwiftAutomator.shared.completedUploadedCount;
}

- (NSString *)failureReason {
    return VKSTYandexSwiftAutomator.shared.failureReason;
}

- (BOOL)isRunning {
    return VKSTYandexSwiftAutomator.shared.isRunning;
}

- (void)ensureHiddenHostAttached {
}

- (void)uploadAlbum:(VKSTLocalAlbumFolder *)album {
    [VKSTYandexSwiftAutomator.shared uploadAlbumWithName:(album.name ?: @"Альбом VK")
                                              audioFiles:(album.audioFiles ?: @[])
                                                coverURL:album.coverURL];
}

- (void)cancel {
    [VKSTYandexSwiftAutomator.shared cancel];
}

@end
