#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const VKSTMusicDownloadProgressNotification;

@interface VKSTMusicDownloader : NSObject

+ (void)syncFolderFromDefaults;
+ (void)beginBackgroundTransfer;
+ (void)endBackgroundTransfer;

+ (BOOL)isDownloadingAlbumKey:(NSString *)albumKey;
+ (BOOL)isAlbumCompletedKey:(NSString *)albumKey;
+ (NSInteger)activeAlbumCompletedCount;
+ (NSInteger)activeAlbumTotalCount;
+ (NSInteger)downloadedCountForAlbumTitle:(NSString *)albumTitle;

+ (NSArray<NSDictionary<NSString *, id> *> *)downloadItems;
+ (NSInteger)activeDownloadCount;
+ (NSInteger)failedDownloadCount;
+ (void)retryDownloadWithId:(NSString *)itemId userAgent:(nullable NSString *)userAgent;
+ (void)retryAllFailedWithUserAgent:(nullable NSString *)userAgent;
+ (void)cancelDownloadWithId:(NSString *)itemId;
+ (void)clearFinishedDownloads;

+ (void)downloadTrackWithTitle:(NSString *)title
                        artist:(NSString *)artist
                         album:(nullable NSString *)album
                      coverURL:(nullable NSString *)coverURL
                     streamURL:(NSString *)streamURL
                     userAgent:(nullable NSString *)userAgent;

+ (void)downloadAlbumWithKey:(NSString *)albumKey
                       title:(NSString *)title
                      artist:(NSString *)artist
                    coverURL:(nullable NSString *)coverURL
                      tracks:(NSArray<NSDictionary<NSString *, id> *> *)tracks
                resolvedURLs:(NSDictionary<NSString *, NSString *> *)resolvedURLs
                   userAgent:(nullable NSString *)userAgent;

+ (void)cancelAllDownloads;

@end

@interface VKSTLogger : NSObject

+ (BOOL)isEnabled;
+ (void)setEnabled:(BOOL)enabled;
+ (void)startConnectionMonitoringIfNeeded;
+ (void)refreshConnectionState:(NSString *)reason;
+ (void)logCategory:(NSString *)category message:(NSString *)message;
+ (NSInteger)entryCount;
+ (NSString *)formattedLogText;
+ (void)clear;

@end

NS_ASSUME_NONNULL_END
