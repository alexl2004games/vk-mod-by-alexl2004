#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VKSTMusicMenuViewController : UIViewController
@end

@interface VKSTYandexWebViewController : UIViewController
- (instancetype)initWithInitialURL:(NSURL *)url
                        folderName:(NSString *)folderName
                 currentAlbumTitle:(nullable NSString *)albumTitle;
@end

NS_ASSUME_NONNULL_END
