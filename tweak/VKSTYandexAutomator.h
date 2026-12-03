#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import "VKMusicLibrary.h"

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const VKSTYandexAutomatorDidChangeNotification;

typedef NS_ENUM(NSInteger, VKSTYandexPhase) {
    VKSTYandexPhaseIdle = 0,
    VKSTYandexPhaseCheckingAuth,
    VKSTYandexPhaseNeedsLogin,
    VKSTYandexPhaseCreatingPlaylist,
    VKSTYandexPhaseRenamingPlaylist,
    VKSTYandexPhaseUploadingCover,
    VKSTYandexPhaseUploadingTracks,
    VKSTYandexPhaseCompleted,
    VKSTYandexPhaseFailed
};

@interface VKSTYandexAutomator : NSObject
+ (instancetype)shared;

@property (nonatomic, assign, readonly) VKSTYandexPhase phase;
@property (nonatomic, copy, readonly) NSString *statusMessage;
@property (nonatomic, assign, readonly) double progress;
@property (nonatomic, copy, nullable, readonly) NSString *activeAlbumName;
@property (nonatomic, strong, nullable, readonly) NSURL *completedPlaylistURL;
@property (nonatomic, assign, readonly) NSInteger completedUploadedCount;
@property (nonatomic, copy, nullable, readonly) NSString *failureReason;
@property (nonatomic, assign, readonly) BOOL isRunning;

- (void)ensureHiddenHostAttached;
- (void)uploadAlbum:(VKSTLocalAlbumFolder *)album;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
