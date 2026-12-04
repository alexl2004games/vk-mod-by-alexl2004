#import "VKMusicLibrary.h"
#import "VKMusicDownloader.h"
#import <os/lock.h>

NSNotificationName const VKSTMusicLibraryDidChangeNotification = @"VKSTMusicLibraryDidChangeNotification";

static NSString *const kPrefFolderBookmark = @"vkm_music_folder_bookmark";
static NSString *const kPrefFolderName     = @"vkm_music_folder_name";

@implementation VKSTMusicTrack
@end

@implementation VKSTMusicPlaylist
@end

@implementation VKSTMusicArtist
@end

@implementation VKSTOpenArtist
@end

@implementation VKSTOpenAlbum
@end

@implementation VKSTLocalAlbumFolder
@end

@interface VKSTMusicLibraryManager ()
@property (nonatomic, strong, nullable) NSData *folderBookmarkData;
@end

@implementation VKSTMusicLibraryManager {
    os_unfair_lock _lock;
    NSString *_selectedFolderName;
    NSData *_folderBookmarkData;
}

+ (instancetype)shared {
    static VKSTMusicLibraryManager *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[VKSTMusicLibraryManager alloc] init];
    });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _lock = OS_UNFAIR_LOCK_INIT;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        _folderBookmarkData = [ud dataForKey:kPrefFolderBookmark];
        _selectedFolderName = [[ud stringForKey:kPrefFolderName] copy] ?: @"Файлы → VK → VK Music";
    }
    return self;
}

- (NSString *)selectedFolderName {
    os_unfair_lock_lock(&_lock);
    NSString *name = _selectedFolderName;
    os_unfair_lock_unlock(&_lock);
    return name;
}

- (NSData *)folderBookmarkData {
    os_unfair_lock_lock(&_lock);
    NSData *data = _folderBookmarkData;
    os_unfair_lock_unlock(&_lock);
    return data;
}

- (BOOL)hasCustomFolder {
    return self.folderBookmarkData != nil;
}

- (void)notifyChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:VKSTMusicLibraryDidChangeNotification object:self];
    });
}

- (void)setMusicFolderURL:(NSURL *)url {
    BOOL didStart = [url startAccessingSecurityScopedResource];
    NSError *err = nil;
    NSData *bookmark = [url bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
                     includingResourceValuesForKeys:nil
                                      relativeToURL:nil
                                              error:&err];
    if (didStart) [url stopAccessingSecurityScopedResource];
    if (bookmark && !err) {
        NSString *name = url.lastPathComponent.length > 0 ? [url.lastPathComponent copy] : @"Выбранная папка";
        os_unfair_lock_lock(&_lock);
        _folderBookmarkData = bookmark;
        _selectedFolderName = name;
        os_unfair_lock_unlock(&_lock);
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setObject:bookmark forKey:kPrefFolderBookmark];
        [ud setObject:name forKey:kPrefFolderName];
        [VKSTMusicDownloader syncFolderFromDefaults];
        [self notifyChanged];
    }
}

- (void)resetToDefaultFolder {
    os_unfair_lock_lock(&_lock);
    _folderBookmarkData = nil;
    _selectedFolderName = @"Файлы → VK → VK Music";
    os_unfair_lock_unlock(&_lock);
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud removeObjectForKey:kPrefFolderBookmark];
    [ud removeObjectForKey:kPrefFolderName];
    [VKSTMusicDownloader syncFolderFromDefaults];
    [self notifyChanged];
}

- (id)withResolvedRootFolder:(id (^)(NSURL *rootFolder))block {
    NSURL *resolvedExternal = nil;
    NSData *bookmark = self.folderBookmarkData;
    if (bookmark) {
        BOOL isStale = NO;
        NSError *err = nil;
        NSURL *folderURL = [NSURL URLByResolvingBookmarkData:bookmark
                                                     options:0
                                               relativeToURL:nil
                                         bookmarkDataIsStale:&isStale
                                                       error:&err];
        if (folderURL && !err) {
            resolvedExternal = folderURL;
            if (isStale) [self setMusicFolderURL:folderURL];
        }
    }
    NSURL *rootFolder = nil;
    BOOL accessing = NO;
    if (resolvedExternal) {
        accessing = [resolvedExternal startAccessingSecurityScopedResource];
        rootFolder = resolvedExternal;
    } else {
        NSURL *docs = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject
            ?: [NSURL fileURLWithPath:NSTemporaryDirectory()];
        NSURL *defMusic = [docs URLByAppendingPathComponent:@"VK Music" isDirectory:YES];
        [[NSFileManager defaultManager] createDirectoryAtURL:defMusic withIntermediateDirectories:YES attributes:nil error:nil];
        rootFolder = defMusic;
    }
    id result = block(rootFolder);
    if (accessing) {
        [resolvedExternal stopAccessingSecurityScopedResource];
    }
    return result;
}

- (NSArray<VKSTLocalAlbumFolder *> *)listLocalAlbums {
    NSSet<NSString *> *audioExts = [NSSet setWithObjects:@"mp3", @"m4a", @"aac", @"wav", @"flac", nil];
    return [self withResolvedRootFolder:^id(NSURL *rootFolder) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSURL *> *entries = [fm contentsOfDirectoryAtURL:rootFolder
                                      includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                                                         options:NSDirectoryEnumerationSkipsHiddenFiles
                                                           error:nil];
        if (!entries) return @[];
        NSMutableArray<VKSTLocalAlbumFolder *> *albums = [NSMutableArray array];
        NSMutableArray<NSURL *> *looseAudio = [NSMutableArray array];

        for (NSURL *entry in entries) {
            NSNumber *isDirNum = nil;
            [entry getResourceValue:&isDirNum forKey:NSURLIsDirectoryKey error:nil];
            if (isDirNum.boolValue) {
                NSArray<NSURL *> *children = [fm contentsOfDirectoryAtURL:entry
                                               includingPropertiesForKeys:nil
                                                                  options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                    error:nil];
                if (!children) continue;
                NSMutableArray<NSURL *> *audio = [NSMutableArray array];
                NSURL *cover = nil;
                for (NSURL *ch in children) {
                    NSString *ext = ch.pathExtension.lowercaseString;
                    NSString *lowerName = ch.lastPathComponent.lowercaseString;
                    if ([audioExts containsObject:ext]) {
                        [audio addObject:ch];
                    } else if ([lowerName isEqualToString:@"cover.jpg"] || [lowerName isEqualToString:@"cover.jpeg"] || [lowerName isEqualToString:@"cover.png"]) {
                        cover = ch;
                    }
                }
                if (audio.count == 0) continue;
                [audio sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
                    return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent];
                }];
                VKSTLocalAlbumFolder *folder = [[VKSTLocalAlbumFolder alloc] init];
                folder.folderId = entry.path;
                folder.name = entry.lastPathComponent;
                folder.folderURL = entry;
                folder.audioFiles = audio;
                folder.coverURL = cover;
                [albums addObject:folder];
            } else if ([audioExts containsObject:entry.pathExtension.lowercaseString]) {
                [looseAudio addObject:entry];
            }
        }
        [albums sortUsingComparator:^NSComparisonResult(VKSTLocalAlbumFolder *a, VKSTLocalAlbumFolder *b) {
            return [a.name localizedCaseInsensitiveCompare:b.name];
        }];
        if (looseAudio.count > 0) {
            [looseAudio sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
                return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent];
            }];
            VKSTLocalAlbumFolder *loose = [[VKSTLocalAlbumFolder alloc] init];
            loose.folderId = rootFolder.path;
            loose.name = @"Отдельные треки";
            loose.folderURL = rootFolder;
            loose.audioFiles = looseAudio;
            loose.coverURL = nil;
            [albums addObject:loose];
        }
        return albums;
    }];
}

- (void)listLocalAlbumsWithCompletion:(void (^)(NSArray<VKSTLocalAlbumFolder *> *albums))completion {
    if (!completion) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<VKSTLocalAlbumFolder *> *albums = [self listLocalAlbums];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(albums ?: @[]);
        });
    });
}

- (NSData *)readFileDataAtURL:(NSURL *)fileURL {
    return [self withResolvedRootFolder:^id(NSURL *rootFolder) {
        return [NSData dataWithContentsOfURL:fileURL];
    }];
}

@end
