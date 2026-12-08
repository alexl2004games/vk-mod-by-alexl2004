#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VKSTMusicMenuViewController : UIViewController
@property (nonatomic, assign) BOOL embeddedInUnifiedTab;
@end

@interface VKSTDownloadsViewController : UITableViewController
@end

@interface VKSTUnifiedMusicTabController : UIViewController
@property (nonatomic, strong, readonly) VKSTMusicMenuViewController *musicMenuController;
@property (nonatomic, strong, nullable, readonly) UIViewController *originalMusicController;
- (instancetype)initWithOriginalMusicController:(nullable UIViewController *)origVC
                                    defaultMode:(NSInteger)defaultMode;
- (void)updateOriginalMusicController:(nullable UIViewController *)origVC;
- (void)detachOriginalMusicController;
- (void)applyDefaultMode:(NSInteger)defaultMode;
- (void)updateHeaderBackButton;
@end

@interface VKSTYandexWebViewController : UIViewController
- (instancetype)initWithInitialURL:(NSURL *)url
                        folderName:(NSString *)folderName
                 currentAlbumTitle:(nullable NSString *)albumTitle;
@end

FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *VKSTCopyVKAPISessionParams(void);
FOUNDATION_EXPORT void VKSTClearVKAPISessionParams(void);

NS_ASSUME_NONNULL_END
