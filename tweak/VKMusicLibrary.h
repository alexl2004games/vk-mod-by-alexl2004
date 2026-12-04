#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const VKSTMusicLibraryDidChangeNotification;

@interface VKSTMusicTrack : NSObject
@property (nonatomic, copy) NSString *fullId;
@property (nonatomic, copy) NSString *baseId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *duration;
@property (nonatomic, strong, nullable) NSURL *coverURL;
@end

@interface VKSTMusicPlaylist : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *href;
@property (nonatomic, strong, nullable) NSURL *coverURL;
@end

@interface VKSTMusicArtist : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *href;
@property (nonatomic, strong, nullable) NSURL *photoURL;
@end

@interface VKSTOpenArtist : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *href;
@property (nonatomic, strong, nullable) NSURL *photoURL;
@property (nonatomic, copy) NSArray<VKSTMusicPlaylist *> *albums;
@property (nonatomic, copy) NSArray<VKSTMusicTrack *> *tracks;
@end

@interface VKSTOpenAlbum : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, strong, nullable) NSURL *coverURL;
@property (nonatomic, copy) NSString *href;
@property (nonatomic, copy) NSString *followHash;
@property (nonatomic, copy) NSArray<VKSTMusicTrack *> *tracks;
@end

@interface VKSTLocalAlbumFolder : NSObject
@property (nonatomic, copy) NSString *folderId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) NSURL *folderURL;
@property (nonatomic, copy) NSArray<NSURL *> *audioFiles;
@property (nonatomic, strong, nullable) NSURL *coverURL;
@end

@interface VKSTMusicLibraryManager : NSObject
+ (instancetype)shared;

@property (nonatomic, copy, readonly) NSString *selectedFolderName;
@property (nonatomic, assign, readonly) BOOL hasCustomFolder;

- (void)setMusicFolderURL:(NSURL *)url;
- (void)resetToDefaultFolder;
- (NSArray<VKSTLocalAlbumFolder *> *)listLocalAlbums;
- (void)listLocalAlbumsWithCompletion:(void (^)(NSArray<VKSTLocalAlbumFolder *> *albums))completion;
- (nullable NSData *)readFileDataAtURL:(NSURL *)fileURL;
@end

NS_ASSUME_NONNULL_END
