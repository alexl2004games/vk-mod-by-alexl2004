#import "VKSTYandexAutomator.h"
#import "VKMusicJSBridge.h"
#import "VKMusicDownloader.h"

NSNotificationName const VKSTYandexAutomatorDidChangeNotification = @"VKSTYandexAutomatorDidChangeNotification";

static NSString *const kYandexDesktopUA =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

@interface VKSTYandexAutomator () <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong, nullable) UIView *hiddenHost;
@property (nonatomic, assign) VKSTYandexPhase phase;
@property (nonatomic, copy) NSString *statusMessage;
@property (nonatomic, assign) double progress;
@property (nonatomic, copy, nullable) NSString *activeAlbumName;
@property (nonatomic, assign) NSInteger activeTotalCount;
@property (nonatomic, assign) NSInteger activeUploadedCount;
@property (nonatomic, strong, nullable) NSURL *completedPlaylistURL;
@property (nonatomic, assign) NSInteger completedUploadedCount;
@property (nonatomic, copy, nullable) NSString *failureReason;
@property (nonatomic, assign) NSUInteger runToken;
@property (nonatomic, assign) BOOL bgTransferActive;
@property (nonatomic, strong) dispatch_queue_t pipelineQueue;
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

- (instancetype)init {
    if (self = [super init]) {
        _phase = VKSTYandexPhaseIdle;
        _statusMessage = @"Выберите скачанный альбом";
        _progress = 0.0;
        _pipelineQueue = dispatch_queue_create("com.vkst.yandex.automator", DISPATCH_QUEUE_SERIAL);

        WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
        config.websiteDataStore = [WKWebsiteDataStore defaultDataStore];
        config.defaultWebpagePreferences.allowsContentJavaScript = YES;
        config.defaultWebpagePreferences.preferredContentMode = WKContentModeDesktop;
        config.allowsInlineMediaPlayback = YES;

        WKUserScript *script = [[WKUserScript alloc] initWithSource:VKSTYandexAutomationScript()
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:NO];
        [config.userContentController addUserScript:script];

        _webView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 1280, 900) configuration:config];
        _webView.customUserAgent = kYandexDesktopUA;
        _webView.navigationDelegate = self;
        _webView.UIDelegate = self;
    }
    return self;
}

- (BOOL)isRunning {
    switch (self.phase) {
        case VKSTYandexPhaseCheckingAuth:
        case VKSTYandexPhaseCreatingPlaylist:
        case VKSTYandexPhaseRenamingPlaylist:
        case VKSTYandexPhaseUploadingCover:
        case VKSTYandexPhaseUploadingTracks:
            return YES;
        default:
            return NO;
    }
}

- (void)ensureHiddenHostAttached {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.hiddenHost.superview != nil) return;
        UIWindow *keyWindow = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { keyWindow = w; break; }
            }
            if (keyWindow) break;
        }
        if (!keyWindow) return;
        if (!self.hiddenHost) {
            UIView *host = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
            host.clipsToBounds = YES;
            host.alpha = 0.001;
            host.userInteractionEnabled = NO;
            self.webView.frame = CGRectMake(0, 0, 1280, 900);
            [host addSubview:self.webView];
            self.hiddenHost = host;
        }
        [keyWindow addSubview:self.hiddenHost];
    });
}

- (void)notifyChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:VKSTYandexAutomatorDidChangeNotification object:self];
    });
}

- (void)setPhase:(VKSTYandexPhase)phase status:(NSString *)status progress:(double)prog {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.phase = phase;
        self.statusMessage = status;
        self.progress = prog;
        [[NSNotificationCenter defaultCenter] postNotificationName:VKSTYandexAutomatorDidChangeNotification object:self];
    });
}

- (void)releaseWebViewMemory {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.webView stopLoading];
        [self.webView loadHTMLString:@"" baseURL:nil];
    });
}

- (void)setBackgroundTransferActive:(BOOL)active {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (active && !self.bgTransferActive) {
            self.bgTransferActive = YES;
            [VKSTMusicDownloader beginBackgroundTransfer];
        } else if (!active && self.bgTransferActive) {
            self.bgTransferActive = NO;
            [VKSTMusicDownloader endBackgroundTransfer];
        }
    });
}

- (void)cancel {
    self.runToken++;
    [self releaseWebViewMemory];
    [self setBackgroundTransferActive:NO];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.phase = VKSTYandexPhaseIdle;
        self.progress = 0.0;
        self.statusMessage = @"Отменено";
        self.failureReason = nil;
        [[NSNotificationCenter defaultCenter] postNotificationName:VKSTYandexAutomatorDidChangeNotification object:self];
    });
}

- (id)evalJSSync:(NSString *)js {
    __block id result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.webView evaluateJavaScript:js completionHandler:^(id res, NSError *err) {
            result = res;
            dispatch_semaphore_signal(sem);
        }];
    });
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)));
    return result;
}

- (id)callAsyncJSSync:(NSString *)body arguments:(NSDictionary *)args {
    __block id result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.webView callAsyncJavaScript:body
                                arguments:args
                                  inFrame:nil
                           inContentWorld:[WKContentWorld pageWorld]
                        completionHandler:^(id res, NSError *err) {
            result = res;
            dispatch_semaphore_signal(sem);
        }];
    });
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)));
    return result;
}

- (void)uploadAlbum:(VKSTLocalAlbumFolder *)album {
    [self ensureHiddenHostAttached];
    [self setBackgroundTransferActive:YES];
    NSUInteger myToken = ++self.runToken;
    self.activeAlbumName = album.name;
    self.activeTotalCount = (NSInteger)album.audioFiles.count;
    self.activeUploadedCount = 0;
    self.completedPlaylistURL = nil;
    self.completedUploadedCount = 0;
    self.failureReason = nil;

    dispatch_async(self.pipelineQueue, ^{
        [self runPipelineForAlbum:album token:myToken];
    });
}

- (void)failWithReason:(NSString *)reason token:(NSUInteger)token {
    if (self.runToken != token) return;
    [self setBackgroundTransferActive:NO];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.failureReason = reason;
        self.phase = VKSTYandexPhaseFailed;
        self.statusMessage = reason;
        [[NSNotificationCenter defaultCenter] postNotificationName:VKSTYandexAutomatorDidChangeNotification object:self];
    });
}

- (void)runPipelineForAlbum:(VKSTLocalAlbumFolder *)album token:(NSUInteger)token {
    if (album.audioFiles.count == 0) {
        [self failWithReason:@"В выбранном альбоме нет аудиофайлов" token:token];
        return;
    }
    NSInteger total = (NSInteger)album.audioFiles.count;
    [self setPhase:VKSTYandexPhaseCheckingAuth status:@"Проверка входа в Яндекс Музыку…" progress:0.05];

    dispatch_async(dispatch_get_main_queue(), ^{
        NSURL *url = [NSURL URLWithString:@"https://music.yandex.ru/collection/playlists"];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
        [req setValue:kYandexDesktopUA forHTTPHeaderField:@"User-Agent"];
        [self.webView loadRequest:req];
    });

    // Step 1: Wait for collection or login
    NSString *probeState = @"loading";
    for (int attempt = 0; attempt < 40; attempt++) {
        if (self.runToken != token) return;
        usleep(450000);
        id res = [self evalJSSync:@"window.__vkmYandexProbe ? window.__vkmYandexProbe() : 'loading'"];
        if ([res isKindOfClass:[NSString class]]) {
            probeState = (NSString *)res;
            if ([probeState isEqualToString:@"ready_collection"] || [probeState isEqualToString:@"needs_login"]) {
                break;
            }
        }
    }

    if ([probeState isEqualToString:@"needs_login"]) {
        [self setBackgroundTransferActive:NO];
        [self setPhase:VKSTYandexPhaseNeedsLogin status:@"Нужен вход в аккаунт Яндекса" progress:0.05];
        return;
    }
    if (![probeState isEqualToString:@"ready_collection"]) {
        [self failWithReason:@"Не удалось открыть «Коллекцию» Яндекс Музыки." token:token];
        return;
    }

    // Step 2: Click "Create playlist"
    [self setPhase:VKSTYandexPhaseCreatingPlaylist
            status:[NSString stringWithFormat:@"Создание плейлиста «%@»…", album.name]
          progress:0.14];
    id clickRes = [self evalJSSync:@"window.__vkmYandexClickCreatePlaylist ? window.__vkmYandexClickCreatePlaylist() : 'missing'"];
    if (![clickRes isKindOfClass:[NSString class]] || ![(NSString *)clickRes hasPrefix:@"clicked:"]) {
        [self failWithReason:@"Кнопка создания плейлиста не найдена." token:token];
        return;
    }

    // Step 3: Wait for new playlist page
    BOOL playlistReady = NO;
    BOOL handledModal = NO;
    for (int attempt = 0; attempt < 30; attempt++) {
        if (self.runToken != token) return;
        usleep(400000);
        if (!handledModal && attempt == 3) {
            id modalRes = [self callAsyncJSSync:@"return window.__vkmYandexHandleCreateModal ? window.__vkmYandexHandleCreateModal(t) : 'missing';"
                                      arguments:@{@"t": album.name ?: @""}];
            if ([modalRes isKindOfClass:[NSString class]] && [(NSString *)modalRes isEqualToString:@"submitted_modal"]) {
                handledModal = YES;
            }
        }
        id readyRes = [self evalJSSync:@"window.__vkmYandexIsPlaylistReady ? window.__vkmYandexIsPlaylistReady() : false"];
        if ([readyRes respondsToSelector:@selector(boolValue)] && [readyRes boolValue]) {
            playlistReady = YES;
            break;
        }
    }
    if (!playlistReady) {
        [self failWithReason:@"Плейлист создан, но кнопка загрузки не появилась." token:token];
        return;
    }

    // Step 4: Rename playlist
    [self setPhase:VKSTYandexPhaseRenamingPlaylist
            status:[NSString stringWithFormat:@"Переименование в «%@»…", album.name]
          progress:0.22];
    id startedRename = [self evalJSSync:@"window.__vkmYandexStartRename ? window.__vkmYandexStartRename() : false"];
    if ([startedRename respondsToSelector:@selector(boolValue)] && [startedRename boolValue]) {
        usleep(600000);
        [self callAsyncJSSync:@"return window.__vkmYandexCommitRename ? window.__vkmYandexCommitRename(title) : false;"
                    arguments:@{@"title": album.name ?: @""}];
        usleep(800000);
    }

    // Step 5: Upload cover image if present
    VKSTMusicLibraryManager *downloader = [VKSTMusicLibraryManager shared];
    if (album.coverURL) {
        NSData *coverData = [downloader readFileDataAtURL:album.coverURL];
        if (coverData.length > 0) {
            [self setPhase:VKSTYandexPhaseUploadingCover status:@"Загрузка обложки…" progress:0.28];
            BOOL isPNG = [album.coverURL.pathExtension.lowercaseString isEqualToString:@"png"];
            NSString *mime = isPNG ? @"image/png" : @"image/jpeg";
            NSString *b64 = [coverData base64EncodedStringWithOptions:0];
            [self callAsyncJSSync:@"return window.__vkmYandexInjectFile ? window.__vkmYandexInjectFile(b64, name, mime, 'image') : 'missing';"
                        arguments:@{@"b64": b64, @"name": album.coverURL.lastPathComponent ?: @"cover.jpg", @"mime": mime}];
            usleep(1500000);
        }
    }

    // Step 6: Upload tracks in batches of 10
    NSInteger uploaded = 0;
    const NSInteger batchSize = 10;
    double curProg = 0.30;

    for (NSInteger batchStart = 0; batchStart < total; batchStart += batchSize) {
        if (self.runToken != token) { [self releaseWebViewMemory]; return; }
        NSInteger batchEnd = MIN(batchStart + batchSize, total);
        [self evalJSSync:@"window.__vkmYandexClearStaged && window.__vkmYandexClearStaged(); window.__vkmYandexResetUploadCounters && window.__vkmYandexResetUploadCounters();"];

        NSInteger stagedCount = 0;
        for (NSInteger idx = batchStart; idx < batchEnd; idx++) {
            if (self.runToken != token) { [self releaseWebViewMemory]; return; }
            NSURL *fileURL = album.audioFiles[(NSUInteger)idx];
            NSString *fileName = fileURL.lastPathComponent ?: @"track.mp3";
            double baseProg = 0.30 + 0.68 * ((double)uploaded / (double)MAX(1, total));
            if (baseProg > curProg) curProg = baseProg;
            [self setPhase:VKSTYandexPhaseUploadingTracks
                    status:[NSString stringWithFormat:@"Подготовка треков: %ld из %ld…", (long)(idx + 1), (long)total]
                  progress:curProg];

            NSString *b64 = nil;
            @autoreleasepool {
                NSData *data = [downloader readFileDataAtURL:fileURL];
                if (data.length > 0) b64 = [data base64EncodedStringWithOptions:0];
            }
            if (b64.length == 0) continue;
            NSString *ext = fileURL.pathExtension.lowercaseString;
            NSString *mime = [ext isEqualToString:@"mp3"] ? @"audio/mpeg" : ([ext isEqualToString:@"m4a"] ? @"audio/mp4" : @"audio/aac");
            id countRes = [self callAsyncJSSync:@"return window.__vkmYandexStageAudio ? window.__vkmYandexStageAudio(b64, name, mime) : -1;"
                                      arguments:@{@"b64": b64, @"name": fileName, @"mime": mime}];
            if ([countRes respondsToSelector:@selector(integerValue)] && [countRes integerValue] > 0) {
                stagedCount = [countRes integerValue];
            }
        }
        if (stagedCount <= 0) continue;

        [self setPhase:VKSTYandexPhaseUploadingTracks
                status:[NSString stringWithFormat:@"Загрузка треков %ld–%ld из %ld…", (long)(batchStart + 1), (long)batchEnd, (long)total]
              progress:curProg];
        id commitRes = [self evalJSSync:@"window.__vkmYandexCommitStagedAudio ? window.__vkmYandexCommitStagedAudio() : 'missing'"];
        if ([commitRes isKindOfClass:[NSString class]] && [(NSString *)commitRes isEqualToString:@"ok"]) {
            usleep(1200000);
            NSInteger maxPolls = MAX(60, stagedCount * 24);
            NSInteger consecutiveIdle = 0;
            for (NSInteger p = 0; p < maxPolls; p++) {
                if (self.runToken != token) { [self releaseWebViewMemory]; return; }
                id statsObj = [self evalJSSync:@"window.__vkmYandexUploadStats ? window.__vkmYandexUploadStats() : {idle:true,active:0,completed:0}"];
                if ([statsObj isKindOfClass:[NSDictionary class]]) {
                    NSDictionary *stats = (NSDictionary *)statsObj;
                    BOOL isIdle = [stats[@"idle"] boolValue];
                    NSInteger completedReqs = [stats[@"completed"] integerValue];
                    NSInteger approxDone = MIN(total, uploaded + MIN(stagedCount, MAX(0, completedReqs / 2)));
                    self.activeUploadedCount = approxDone;
                    double uploadProg = 0.30 + 0.68 * ((double)approxDone / (double)MAX(1, total));
                    if (uploadProg > curProg) {
                        curProg = uploadProg;
                        [self setPhase:VKSTYandexPhaseUploadingTracks
                                status:[NSString stringWithFormat:@"Загрузка в Яндекс Музыку: %ld из %ld…", (long)approxDone, (long)total]
                              progress:curProg];
                    }
                    if (isIdle) {
                        consecutiveIdle++;
                        if (consecutiveIdle >= 4) break;
                    } else {
                        consecutiveIdle = 0;
                    }
                }
                usleep(500000);
            }
            uploaded += stagedCount;
            self.activeUploadedCount = uploaded;
        }
    }

    __block NSURL *finalURL = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        finalURL = self.webView.URL;
    });
    [self releaseWebViewMemory];
    [self setBackgroundTransferActive:NO];

    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.runToken != token) return;
        self.completedPlaylistURL = finalURL;
        self.completedUploadedCount = uploaded;
        self.activeUploadedCount = uploaded;
        self.progress = 1.0;
        self.statusMessage = [NSString stringWithFormat:@"Готово! Загружено треков: %ld из %ld", (long)uploaded, (long)total];
        self.phase = VKSTYandexPhaseCompleted;
        [[NSNotificationCenter defaultCenter] postNotificationName:VKSTYandexAutomatorDidChangeNotification object:self];
    });
}

#pragma mark - WKNavigationDelegate & WKUIDelegate

- (void)webView:(WKWebView *)webView
decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
    preferences:(WKWebpagePreferences *)preferences
decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))decisionHandler {
    preferences.preferredContentMode = WKContentModeDesktop;
    preferences.allowsContentJavaScript = YES;
    decisionHandler(WKNavigationActionPolicyAllow, preferences);
}

- (WKWebView *)webView:(WKWebView *)webView
createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
   forNavigationAction:(WKNavigationAction *)navigationAction
        windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (!navigationAction.targetFrame) {
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

@end
