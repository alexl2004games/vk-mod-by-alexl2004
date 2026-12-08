#import "VKMusicMenu.h"
#import "VKMusicLibrary.h"
#import "VKSTYandexAutomator.h"
#import "VKMusicJSBridge.h"
#import "VKMusicDownloader.h"

NSNotificationName const VKSTMusicDownloadProgressNotification = @"VKSTMusicDownloadProgressNotification";
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <WebKit/WebKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kDesktopUA =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

static NSString *const kSearchHistoryKey     = @"vkm_music_search_history";
static NSString *const kSearchHistoryDateKey = @"vkm_music_search_history_date";
static const NSUInteger kMaxSearchHistory    = 15;

#pragma mark - Async Image Cache

static NSCache<NSURL *, UIImage *> *VKSTImageCache(void) {
    static NSCache<NSURL *, UIImage *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 120;
        cache.totalCostLimit = 32 * 1024 * 1024;
    });
    return cache;
}

static const void *kVKSTImageURLKey = &kVKSTImageURLKey;

static NSURLSession *VKSTImageSession(void) {
    static NSURLSession *session = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.HTTPMaximumConnectionsPerHost = 6;
        cfg.timeoutIntervalForRequest = 15;
        cfg.timeoutIntervalForResource = 30;
        session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return session;
}

static void VKSTLoadImageIntoView(UIImageView *imageView, NSURL * _Nullable url) {
    imageView.image = nil;
    if (!url || ![url.scheme.lowercaseString isEqualToString:@"https"]) {
        objc_setAssociatedObject(imageView, kVKSTImageURLKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return;
    }
    UIImage *cached = [VKSTImageCache() objectForKey:url];
    if (cached) {
        objc_setAssociatedObject(imageView, kVKSTImageURLKey, url.absoluteString, OBJC_ASSOCIATION_COPY_NONATOMIC);
        imageView.image = cached;
        return;
    }
    NSURL *targetURL = [url copy];
    NSString *targetKey = targetURL.absoluteString ?: @"";
    objc_setAssociatedObject(imageView, kVKSTImageURLKey, targetKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    __weak UIImageView *weakIV = imageView;
    [[VKSTImageSession() dataTaskWithURL:targetURL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data || err) return;
        if ([resp isKindOfClass:[NSHTTPURLResponse class]]) {
            NSInteger code = ((NSHTTPURLResponse *)resp).statusCode;
            if (code < 200 || code >= 300) return;
        }
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        NSUInteger cost = (NSUInteger)(img.size.width * img.size.height * img.scale * img.scale * 4.0);
        [VKSTImageCache() setObject:img forKey:targetURL cost:cost];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *iv = weakIV;
            if (!iv) return;
            NSString *currentKey = objc_getAssociatedObject(iv, kVKSTImageURLKey);
            if ([currentKey isEqualToString:targetKey]) {
                iv.image = img;
            }
        });
    }] resume];
}

static BOOL VKSTIsHostInList(NSString *host, NSArray<NSString *> *domains) {
    if (host.length == 0) return NO;
    for (NSString *domain in domains) {
        if ([host isEqualToString:domain] ||
            (host.length > domain.length &&
             [host hasSuffix:domain] &&
             [host characterAtIndex:(host.length - domain.length - 1)] == '.')) {
            return YES;
        }
    }
    return NO;
}

static BOOL VKSTIsAllowedWebURL(NSURL *url, NSArray<NSString *> *domains) {
    if (!url) return NO;
    NSString *scheme = url.scheme.lowercaseString ?: @"";
    if ([scheme isEqualToString:@"about"]) {
        NSString *abs = url.absoluteString.lowercaseString ?: @"";
        return [abs isEqualToString:@"about:blank"] || [abs isEqualToString:@"about:srcdoc"];
    }
    if (![scheme isEqualToString:@"https"]) return NO;
    return VKSTIsHostInList(url.host.lowercaseString ?: @"", domains);
}

static NSArray<NSString *> *VKSTYandexAllowedDomains(void) {
    return @[@"yandex.ru", @"yandex.com", @"yandex.net", @"yandex.by", @"yandex.kz", @"ya.ru"];
}

static NSArray<NSString *> *VKSTVKAllowedDomains(void) {
    return @[@"vk.com", @"vk.ru", @"vk.me", @"vkontakte.ru", @"mvk.com", @"userapi.com", @"vk-cdn.net", @"vkvideo.ru", @"mail.ru", @"mycdn.me"];
}

#pragma mark - Yandex Music Icon View

@interface VKSTYandexIconView : UIView
- (instancetype)initWithSize:(CGFloat)size;
@end

@implementation VKSTYandexIconView {
    CAGradientLayer *_grad;
    UIImageView *_wave;
    CGFloat _iconSize;
}

- (instancetype)initWithSize:(CGFloat)size {
    if (self = [super initWithFrame:CGRectMake(0, 0, size, size)]) {
        _iconSize = size;
        self.layer.cornerRadius = size * 0.26;
        self.layer.masksToBounds = YES;
        self.userInteractionEnabled = NO;

        _grad = [CAGradientLayer layer];
        _grad.colors = @[
            (__bridge id)[UIColor colorWithRed:1.0 green:0.84 blue:0.05 alpha:1.0].CGColor,
            (__bridge id)[UIColor colorWithRed:1.0 green:0.62 blue:0.0 alpha:1.0].CGColor
        ];
        _grad.startPoint = CGPointMake(0, 0);
        _grad.endPoint = CGPointMake(1, 1);
        [self.layer addSublayer:_grad];

        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.54 weight:UIImageSymbolWeightBlack];
        _wave = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"waveform" withConfiguration:cfg]];
        _wave.tintColor = [UIColor colorWithRed:0.92 green:0.16 blue:0.14 alpha:1.0];
        _wave.contentMode = UIViewContentModeCenter;
        [self addSubview:_wave];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _grad.frame = self.bounds;
    _wave.frame = self.bounds;
}

@end

#pragma mark - VKSTYandexWebViewController

@interface VKSTYandexWebViewController () <WKNavigationDelegate, WKUIDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, strong) NSURL *initialURL;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UIBarButtonItem *backBtn;
@property (nonatomic, assign) BOOL didAutoFinish;
@property (nonatomic, assign) BOOL didVisitPassport;
@property (nonatomic, copy, nullable) void (^onLoginFinished)(void);
@end

@implementation VKSTYandexWebViewController

- (instancetype)initWithInitialURL:(NSURL *)url
                        folderName:(NSString *)folderName
                 currentAlbumTitle:(NSString *)albumTitle {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _initialURL = url ?: [NSURL URLWithString:@"https://music.yandex.ru/collection"];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Яндекс ID";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.backBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.left"] style:UIBarButtonItemStylePlain target:self action:@selector(goBack)];
    self.navigationItem.leftBarButtonItem = self.backBtn;

    UIBarButtonItem *doneBtn = [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];
    UIBarButtonItem *reloadBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"] style:UIBarButtonItemStylePlain target:self action:@selector(reloadPage)];
    self.navigationItem.rightBarButtonItems = @[doneBtn, reloadBtn];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.websiteDataStore = [WKWebsiteDataStore defaultDataStore];
    cfg.defaultWebpagePreferences.allowsContentJavaScript = YES;
    cfg.defaultWebpagePreferences.preferredContentMode = WKContentModeMobile;
    cfg.allowsInlineMediaPlayback = YES;

    self.webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    self.webView.navigationDelegate = self;
    self.webView.UIDelegate = self;
    self.webView.allowsBackForwardNavigationGestures = YES;
    self.webView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.webView];

    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleBar];
    self.progressBar.tintColor = [UIColor systemOrangeColor];
    self.progressBar.hidden = YES;
    self.progressBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.progressBar];

    [NSLayoutConstraint activateConstraints:@[
        [self.webView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.webView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [self.progressBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.progressBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.progressBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];

    NSURLRequest *req = [NSURLRequest requestWithURL:self.initialURL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [self.webView loadRequest:req];
    [self updateNavButtons];
}

- (void)dealloc {
    if (_webView) {
        [_webView stopLoading];
        _webView.navigationDelegate = nil;
        _webView.UIDelegate = nil;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.navigationController.presentationController) {
        self.navigationController.presentationController.delegate = self;
    }
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (self.didAutoFinish) return;
    self.didAutoFinish = YES;
    void (^cb)(void) = self.onLoginFinished;
    self.onLoginFinished = nil;
    if (cb) cb();
}

- (void)goBack { [self.webView goBack]; }
- (void)reloadPage { [self.webView reload]; }

- (void)finishAndDismiss {
    if (self.didAutoFinish) return;
    self.didAutoFinish = YES;
    void (^cb)(void) = self.onLoginFinished;
    self.onLoginFinished = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (void)dismissSelf {
    [self finishAndDismiss];
}

- (void)updateNavButtons {
    self.backBtn.enabled = self.webView.canGoBack;
}

- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(WKNavigation *)navigation {
    self.progressBar.hidden = NO;
    [self.progressBar setProgress:0.35 animated:YES];
    [self updateNavButtons];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [self.progressBar setProgress:1.0 animated:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.progressBar.hidden = YES;
    });
    [self updateNavButtons];

    NSString *host = webView.URL.host.lowercaseString ?: @"";
    BOOL isPassport = VKSTIsHostInList(host, @[@"passport.yandex.ru", @"passport.yandex.com", @"id.yandex.ru", @"id.yandex.com"]);
    BOOL isYandexMusic = VKSTIsHostInList(host, @[@"music.yandex.ru", @"music.yandex.com"]);
    if (isPassport) {
        self.didVisitPassport = YES;
    } else if (self.didVisitPassport && isYandexMusic) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self finishAndDismiss];
        });
    }
}

- (void)webView:(WKWebView *)webView
decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
    preferences:(WKWebpagePreferences *)preferences
decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))decisionHandler {
    if (!VKSTIsAllowedWebURL(navigationAction.request.URL, VKSTYandexAllowedDomains())) {
        decisionHandler(WKNavigationActionPolicyCancel, preferences);
        return;
    }
    preferences.preferredContentMode = WKContentModeMobile;
    preferences.allowsContentJavaScript = YES;
    decisionHandler(WKNavigationActionPolicyAllow, preferences);
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (!navigationAction.targetFrame && VKSTIsAllowedWebURL(navigationAction.request.URL, VKSTYandexAllowedDomains())) {
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

@end

#pragma mark - VKSTYandexAutoUploadViewController

@interface VKSTYandexAutoUploadViewController : UITableViewController
@end

@implementation VKSTYandexAutoUploadViewController {
    NSArray<VKSTLocalAlbumFolder *> *_albums;
    VKSTLocalAlbumFolder *_selectedAlbum;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Яндекс Музыка (Авто)";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];
    _albums = @[];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onAutomatorChanged) name:VKSTYandexAutomatorDidChangeNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    __weak typeof(self) weakSelf = self;
    [[VKSTMusicLibraryManager shared] listLocalAlbumsWithCompletion:^(NSArray<VKSTLocalAlbumFolder *> *albums) {
        typeof(self) s = weakSelf;
        if (!s) return;
        s->_albums = albums ?: @[];
        NSString *targetName = s->_selectedAlbum.name ?: [VKSTYandexAutomator shared].activeAlbumName;
        if (targetName.length > 0) {
            for (VKSTLocalAlbumFolder *alb in s->_albums) {
                if ([alb.name isEqualToString:targetName]) {
                    s->_selectedAlbum = alb;
                    break;
                }
            }
        }
        [s.tableView reloadData];
    }];
}

- (void)onAutomatorChanged {
    [self.tableView reloadData];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return ([VKSTYandexAutomator shared].phase != VKSTYandexPhaseIdle) ? 2 : 1;
}

- (NSInteger)albumsSectionIndex {
    return ([VKSTYandexAutomator shared].phase != VKSTYandexPhaseIdle) ? 1 : 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0 && [self albumsSectionIndex] == 1) return @"Статус загрузки";
    return @"Выберите альбом для загрузки";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == [self albumsSectionIndex]) {
        return @"Приложение само создаст плейлист, переименует его, добавит обложку и загрузит треки в фоне.";
    }
    return nil;
}

- (nullable VKSTLocalAlbumFolder *)resolvedSelectedAlbum {
    if (_selectedAlbum) return _selectedAlbum;
    NSString *activeName = [VKSTYandexAutomator shared].activeAlbumName;
    if (activeName.length == 0) return nil;
    for (VKSTLocalAlbumFolder *alb in _albums) {
        if ([alb.name isEqualToString:activeName]) return alb;
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0 && [self albumsSectionIndex] == 1) {
        VKSTYandexAutomator *a = [VKSTYandexAutomator shared];
        if (a.isRunning || a.phase == VKSTYandexPhaseNeedsLogin ||
            (a.phase == VKSTYandexPhaseCompleted && a.completedPlaylistURL != nil) ||
            (a.phase == VKSTYandexPhaseFailed && [self resolvedSelectedAlbum] != nil)) {
            return 2;
        }
        return 1;
    }
    return MAX((NSInteger)_albums.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    VKSTYandexAutomator *a = [VKSTYandexAutomator shared];
    if (indexPath.section == 0 && [self albumsSectionIndex] == 1) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ym_status"];
            if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ym_status"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = a.activeAlbumName ?: _selectedAlbum.name ?: @"Яндекс Музыка";
            cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
            cell.detailTextLabel.text = a.statusMessage;
            cell.detailTextLabel.numberOfLines = 2;
            cell.detailTextLabel.textColor = (a.phase == VKSTYandexPhaseFailed) ? [UIColor systemRedColor] :
                (a.phase == VKSTYandexPhaseCompleted ? [UIColor systemGreenColor] : [UIColor secondaryLabelColor]);
            if (a.isRunning) {
                UILabel *pct = [[UILabel alloc] init];
                pct.text = [NSString stringWithFormat:@"%d%%", (int)(a.progress * 100)];
                pct.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
                pct.textColor = [UIColor systemOrangeColor];
                [pct sizeToFit];
                cell.accessoryView = pct;
            } else {
                cell.accessoryView = nil;
            }
            return cell;
        } else {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ym_action"];
            if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ym_action"];
            cell.imageView.image = nil;
            if (a.isRunning) {
                cell.textLabel.text = @"Отменить загрузку";
                cell.textLabel.textColor = [UIColor systemRedColor];
            } else if (a.phase == VKSTYandexPhaseNeedsLogin) {
                cell.textLabel.text = @"Войти в аккаунт Яндекса";
                cell.textLabel.textColor = [UIColor systemOrangeColor];
                cell.imageView.image = [UIImage systemImageNamed:@"person.badge.key.fill"];
                cell.imageView.tintColor = [UIColor systemOrangeColor];
            } else if (a.phase == VKSTYandexPhaseCompleted) {
                cell.textLabel.text = @"Открыть плейлист в браузере";
                cell.textLabel.textColor = [UIColor systemBlueColor];
            } else {
                cell.textLabel.text = @"Повторить";
                cell.textLabel.textColor = [UIColor systemOrangeColor];
            }
            return cell;
        }
    }

    if (_albums.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ym_empty"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ym_empty"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Нет локальных альбомов";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"Поместите треки в папку «%@» или выберите папку в Библиотеке.", [VKSTMusicLibraryManager shared].selectedFolderName];
        cell.detailTextLabel.numberOfLines = 3;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    VKSTLocalAlbumFolder *alb = _albums[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ym_album"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ym_album"];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.text = alb.name;
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu треков%@", (unsigned long)alb.audioFiles.count, alb.coverURL ? @" • с обложкой" : @""];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.imageView.image = [UIImage systemImageNamed:(alb.coverURL ? @"square.stack.fill" : @"folder.fill")];
    cell.imageView.tintColor = [UIColor systemOrangeColor];
    UIImageView *up = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.circle.fill"]];
    up.tintColor = a.isRunning ? [UIColor tertiaryLabelColor] : [UIColor systemOrangeColor];
    cell.accessoryView = up;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    VKSTYandexAutomator *a = [VKSTYandexAutomator shared];
    if (indexPath.section == 0 && [self albumsSectionIndex] == 1 && indexPath.row == 1) {
        VKSTLocalAlbumFolder *targetAlbum = [self resolvedSelectedAlbum];
        if (a.isRunning) {
            [a cancel];
        } else if (a.phase == VKSTYandexPhaseNeedsLogin) {
            VKSTYandexWebViewController *web = [[VKSTYandexWebViewController alloc] initWithInitialURL:[NSURL URLWithString:@"https://music.yandex.ru/collection"]
                                                                                            folderName:[VKSTMusicLibraryManager shared].selectedFolderName
                                                                                     currentAlbumTitle:targetAlbum.name];
            __weak typeof(self) weakSelf = self;
            web.onLoginFinished = ^{
                if (targetAlbum) {
                    [[VKSTYandexAutomator shared] uploadAlbum:targetAlbum];
                } else {
                    [weakSelf.tableView reloadData];
                }
            };
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:web];
            nav.modalPresentationStyle = UIModalPresentationPageSheet;
            [self presentViewController:nav animated:YES completion:nil];
        } else if (a.phase == VKSTYandexPhaseCompleted && a.completedPlaylistURL) {
            [[UIApplication sharedApplication] openURL:a.completedPlaylistURL options:@{} completionHandler:nil];
        } else if (a.phase == VKSTYandexPhaseFailed && targetAlbum) {
            _selectedAlbum = targetAlbum;
            [a uploadAlbum:targetAlbum];
        }
        return;
    }

    if (indexPath.section == [self albumsSectionIndex] && _albums.count > 0 && !a.isRunning) {
        _selectedAlbum = _albums[(NSUInteger)indexPath.row];
        [a uploadAlbum:_selectedAlbum];
    }
}

@end

#pragma mark - VKSTDownloadsViewController

@implementation VKSTDownloadsViewController {
    NSArray<NSDictionary<NSString *, id> *> *_items;
    NSArray<NSString *> *_cachedActions;
    NSInteger _cachedFailedCount;
    NSInteger _cachedActiveCount;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Загрузки";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadDownloads) name:VKSTMusicDownloadProgressNotification object:nil];
    [self reloadDownloads];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadDownloads];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reloadDownloads {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reloadDownloads];
        });
        return;
    }
    _items = [VKSTMusicDownloader downloadItems] ?: @[];
    _cachedFailedCount = [VKSTMusicDownloader failedDownloadCount];
    _cachedActiveCount = [VKSTMusicDownloader activeDownloadCount];
    NSMutableArray<NSString *> *kinds = [NSMutableArray array];
    if (_cachedFailedCount > 0) [kinds addObject:@"retry_all"];
    if (_cachedActiveCount > 0) [kinds addObject:@"cancel_all"];
    if (_items.count > 0 && _items.count > (NSUInteger)_cachedActiveCount) [kinds addObject:@"clear_finished"];
    _cachedActions = [kinds copy];
    [self.tableView reloadData];
}

- (NSArray<NSString *> *)actionKinds {
    return _cachedActions ?: @[];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return ([self actionKinds].count > 0) ? 2 : 1;
}

- (NSInteger)itemsSectionIndex {
    return ([self actionKinds].count > 0) ? 1 : 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0 && [self itemsSectionIndex] == 1) return @"Действия";
    if (_items.count == 0) return @"Очередь загрузок";
    return [NSString stringWithFormat:@"Файлы (%lu)", (unsigned long)_items.count];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == [self itemsSectionIndex] && _items.count > 0) {
        return @"Нажмите на трек с ошибкой, чтобы повторить загрузку. Свайпните влево по активной загрузке, чтобы отменить.";
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0 && [self itemsSectionIndex] == 1) return (NSInteger)[self actionKinds].count;
    return MAX((NSInteger)_items.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && [self itemsSectionIndex] == 1) {
        NSString *kind = [self actionKinds][(NSUInteger)indexPath.row];
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dl_action"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"dl_action"];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        if ([kind isEqualToString:@"retry_all"]) {
            cell.textLabel.text = [NSString stringWithFormat:@"Повторить все с ошибкой (%ld)", (long)_cachedFailedCount];
            cell.textLabel.textColor = [UIColor systemOrangeColor];
            cell.imageView.image = [UIImage systemImageNamed:@"arrow.clockwise.circle.fill"];
            cell.imageView.tintColor = [UIColor systemOrangeColor];
        } else if ([kind isEqualToString:@"cancel_all"]) {
            cell.textLabel.text = @"Отменить все загрузки";
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.imageView.image = [UIImage systemImageNamed:@"xmark.circle.fill"];
            cell.imageView.tintColor = [UIColor systemRedColor];
        } else {
            cell.textLabel.text = @"Очистить завершённые";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.imageView.image = [UIImage systemImageNamed:@"trash"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
        }
        return cell;
    }

    if (_items.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dl_empty"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"dl_empty"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Загрузок пока нет";
        cell.detailTextLabel.text = @"Здесь отображаются все скачиваемые треки, их прогресс и ошибки.";
        cell.detailTextLabel.numberOfLines = 2;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    NSDictionary<NSString *, id> *item = _items[(NSUInteger)indexPath.row];
    NSString *name = item[@"displayName"] ?: @"Трек";
    NSString *sub = item[@"subtitle"] ?: @"";
    NSString *state = item[@"state"] ?: @"";
    NSString *errText = item[@"error"] ?: @"";
    double prog = [item[@"progress"] doubleValue];
    BOOL canRetry = [item[@"canRetry"] boolValue];

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dl_item"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"dl_item"];
        UIProgressView *pv = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleBar];
        pv.tag = 7701;
        pv.tintColor = [UIColor systemOrangeColor];
        pv.trackTintColor = [UIColor tertiarySystemFillColor];
        pv.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:pv];
        [NSLayoutConstraint activateConstraints:@[
            [pv.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:54],
            [pv.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [pv.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-2],
            [pv.heightAnchor constraintEqualToConstant:2]
        ]];
    }
    UIProgressView *pv = (UIProgressView *)[cell.contentView viewWithTag:7701];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.text = name;
    cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    cell.detailTextLabel.numberOfLines = 2;

    if ([state isEqualToString:@"downloading"]) {
        int pct = (int)lround(prog * 100.0);
        cell.detailTextLabel.text = sub.length > 0 ? [NSString stringWithFormat:@"%@ • Скачивается %d%%", sub, pct] : [NSString stringWithFormat:@"Скачивается %d%%", pct];
        cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        cell.imageView.image = [UIImage systemImageNamed:@"arrow.down.circle"];
        cell.imageView.tintColor = [UIColor systemOrangeColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        pv.hidden = NO;
        pv.progress = (float)MAX(0.0, MIN(1.0, prog));
    } else if ([state isEqualToString:@"converting"]) {
        cell.detailTextLabel.text = sub.length > 0 ? [NSString stringWithFormat:@"%@ • Сохранение…", sub] : @"Сохранение…";
        cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        cell.imageView.image = [UIImage systemImageNamed:@"gearshape.fill"];
        cell.imageView.tintColor = [UIColor systemOrangeColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        pv.hidden = NO;
        pv.progress = 1.0f;
    } else if ([state isEqualToString:@"completed"]) {
        cell.detailTextLabel.text = sub.length > 0 ? [NSString stringWithFormat:@"%@ • Скачано", sub] : @"Скачано";
        cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        cell.imageView.image = [UIImage systemImageNamed:@"checkmark.circle.fill"];
        cell.imageView.tintColor = [UIColor systemGreenColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        pv.hidden = YES;
    } else if ([state isEqualToString:@"cancelled"]) {
        cell.detailTextLabel.text = canRetry ? @"Отменено • Нажмите, чтобы повторить" : @"Отменено";
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.imageView.image = [UIImage systemImageNamed:@"minus.circle"];
        cell.imageView.tintColor = [UIColor secondaryLabelColor];
        pv.hidden = YES;
    } else {
        NSString *msg = errText.length > 0 ? errText : @"Ошибка загрузки";
        cell.detailTextLabel.text = canRetry ? [NSString stringWithFormat:@"%@ • Нажмите для повтора", msg] : msg;
        cell.detailTextLabel.textColor = [UIColor systemRedColor];
        cell.imageView.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
        cell.imageView.tintColor = [UIColor systemRedColor];
        pv.hidden = YES;
    }
    return cell;
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != [self itemsSectionIndex] || _items.count == 0) return nil;
    NSDictionary<NSString *, id> *item = _items[(NSUInteger)indexPath.row];
    NSString *itemId = item[@"id"];
    NSString *state = item[@"state"] ?: @"";
    BOOL canRetry = [item[@"canRetry"] boolValue];
    if (itemId.length == 0) return nil;
    __weak typeof(self) weakSelf = self;
    if ([state isEqualToString:@"downloading"] || [state isEqualToString:@"converting"]) {
        UIContextualAction *cancelAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Отменить" handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [VKSTMusicDownloader cancelDownloadWithId:itemId];
            [weakSelf reloadDownloads];
            completionHandler(YES);
        }];
        return [UISwipeActionsConfiguration configurationWithActions:@[cancelAction]];
    }
    if (([state isEqualToString:@"failed"] || [state isEqualToString:@"cancelled"]) && canRetry) {
        UIContextualAction *retryAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Повторить" handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [VKSTMusicDownloader retryDownloadWithId:itemId userAgent:kDesktopUA];
            [weakSelf reloadDownloads];
            completionHandler(YES);
        }];
        retryAction.backgroundColor = [UIColor systemOrangeColor];
        return [UISwipeActionsConfiguration configurationWithActions:@[retryAction]];
    }
    return nil;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && [self itemsSectionIndex] == 1) {
        NSString *kind = [self actionKinds][(NSUInteger)indexPath.row];
        if ([kind isEqualToString:@"retry_all"]) {
            [VKSTMusicDownloader retryAllFailedWithUserAgent:kDesktopUA];
        } else if ([kind isEqualToString:@"cancel_all"]) {
            [VKSTMusicDownloader cancelAllDownloads];
        } else {
            [VKSTMusicDownloader clearFinishedDownloads];
        }
        [self reloadDownloads];
        return;
    }
    if (_items.count == 0) return;
    NSDictionary<NSString *, id> *item = _items[(NSUInteger)indexPath.row];
    NSString *itemId = item[@"id"];
    NSString *state = item[@"state"] ?: @"";
    BOOL canRetry = [item[@"canRetry"] boolValue];
    if (itemId.length == 0) return;
    if (([state isEqualToString:@"failed"] || [state isEqualToString:@"cancelled"]) && canRetry) {
        [VKSTMusicDownloader retryDownloadWithId:itemId userAgent:kDesktopUA];
        [self reloadDownloads];
    }
}

@end

@interface VKSTLocalAlbumTracksViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onSelectFile)(NSURL *fileURL, NSString *albumName);
- (instancetype)initWithAlbum:(VKSTLocalAlbumFolder *)album;
@end

@implementation VKSTLocalAlbumTracksViewController {
    VKSTLocalAlbumFolder *_album;
}

- (instancetype)initWithAlbum:(VKSTLocalAlbumFolder *)album {
    if (self = [super initWithStyle:UITableViewStyleInsetGrouped]) {
        _album = album;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _album.name ?: @"Треки";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_album.audioFiles.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"loc_track"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"loc_track"];
    NSURL *fileURL = _album.audioFiles[(NSUInteger)indexPath.row];
    cell.textLabel.text = fileURL.lastPathComponent.stringByDeletingPathExtension ?: @"Трек";
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    cell.imageView.image = [UIImage systemImageNamed:@"music.note"];
    cell.imageView.tintColor = [UIColor systemBlueColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)_album.audioFiles.count) return;
    NSURL *fileURL = _album.audioFiles[(NSUInteger)indexPath.row];
    if (self.onSelectFile) self.onSelectFile(fileURL, _album.name);
}

@end

#pragma mark - VKSTLocalLibraryViewController (Folder Picker, Local Albums & Yandex Trigger)

@interface VKSTLocalLibraryViewController : UITableViewController <UIDocumentPickerDelegate>
@property (nonatomic, copy, nullable) void (^onPlayLocalFile)(NSURL *fileURL, NSString *albumName);
@end

@implementation VKSTLocalLibraryViewController {
    NSArray<VKSTLocalAlbumFolder *> *_albums;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Папка и файлы";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:self action:@selector(dismissSelf)];
    _albums = @[];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadLibrary) name:VKSTMusicLibraryDidChangeNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadLibrary];
}

- (void)reloadLibrary {
    __weak typeof(self) weakSelf = self;
    [[VKSTMusicLibraryManager shared] listLocalAlbumsWithCompletion:^(NSArray<VKSTLocalAlbumFolder *> *albums) {
        typeof(self) s = weakSelf;
        if (!s) return;
        s->_albums = albums ?: @[];
        [s.tableView reloadData];
    }];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"Настройки медиатеки" : @"Локальные альбомы и треки";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return [VKSTMusicLibraryManager shared].hasCustomFolder ? 3 : 2;
    }
    return MAX((NSInteger)_albums.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    VKSTMusicLibraryManager *lib = [VKSTMusicLibraryManager shared];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lib_setting"];
            if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"lib_setting"];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.imageView.image = [UIImage systemImageNamed:@"folder.fill"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
            cell.textLabel.text = @"Папка музыки";
            cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
            cell.detailTextLabel.text = lib.selectedFolderName;
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        } else if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lib_setting"];
            if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"lib_setting"];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = @"Яндекс Музыка (Автозагрузка)";
            cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
            cell.detailTextLabel.text = @"Создать плейлист и загрузить локальные треки";
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            cell.imageView.image = [UIImage systemImageNamed:@"waveform.circle.fill"];
            cell.imageView.tintColor = [UIColor systemOrangeColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        } else {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lib_action"];
            if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"lib_action"];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = @"Сбросить на «Файлы → VK → VK Music»";
            cell.textLabel.textColor = [UIColor systemRedColor];
            return cell;
        }
    }

    if (_albums.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lib_empty"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"lib_empty"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Папка пуста";
        cell.detailTextLabel.text = @"Выберите папку с вашими аудиофайлами (MP3/M4A/AAC/FLAC) для воспроизведения или загрузки в Яндекс Музыку.";
        cell.detailTextLabel.numberOfLines = 3;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    VKSTLocalAlbumFolder *alb = _albums[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lib_album"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"lib_album"];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.text = alb.name;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu треков%@", (unsigned long)alb.audioFiles.count, alb.coverURL ? @" • с обложкой" : @""];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.imageView.image = [UIImage systemImageNamed:@"music.note.list"];
    cell.imageView.tintColor = [UIColor systemBlueColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    UITableViewCell *sourceCell = [tableView cellForRowAtIndexPath:indexPath];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
            picker.allowsMultipleSelection = NO;
            picker.delegate = self;
            if (picker.popoverPresentationController) {
                picker.popoverPresentationController.sourceView = sourceCell ?: self.view;
                picker.popoverPresentationController.sourceRect = sourceCell ? sourceCell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
            }
            [self presentViewController:picker animated:YES completion:nil];
        } else if (indexPath.row == 1) {
            VKSTYandexAutoUploadViewController *ym = [[VKSTYandexAutoUploadViewController alloc] init];
            [self.navigationController pushViewController:ym animated:YES];
        } else {
            [[VKSTMusicLibraryManager shared] resetToDefaultFolder];
        }
        return;
    }

    if (_albums.count == 0) return;
    VKSTLocalAlbumFolder *alb = _albums[(NSUInteger)indexPath.row];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:alb.name
                                                                   message:[NSString stringWithFormat:@"%lu аудиофайлов", (unsigned long)alb.audioFiles.count]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    if (alb.audioFiles.firstObject && self.onPlayLocalFile) {
        NSString *firstTitle = (alb.audioFiles.count > 1) ? @"Воспроизвести первый трек" : @"Воспроизвести";
        [sheet addAction:[UIAlertAction actionWithTitle:firstTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            self.onPlayLocalFile(alb.audioFiles.firstObject, alb.name);
            [self dismissSelf];
        }]];
        if (alb.audioFiles.count > 1) {
            [sheet addAction:[UIAlertAction actionWithTitle:@"Выбрать трек…" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                [self presentTrackPickerForAlbum:alb sourceView:sourceCell];
            }]];
        }
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Загрузить в Яндекс Музыку" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [[VKSTYandexAutomator shared] uploadAlbum:alb];
        VKSTYandexAutoUploadViewController *ym = [[VKSTYandexAutoUploadViewController alloc] init];
        [self.navigationController pushViewController:ym animated:YES];
    }]];
    if (alb.audioFiles.firstObject) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Поделиться файлами" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:alb.audioFiles applicationActivities:nil];
            if (share.popoverPresentationController) {
                share.popoverPresentationController.sourceView = sourceCell ?: self.view;
                share.popoverPresentationController.sourceRect = sourceCell ? sourceCell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
            }
            [self presentViewController:share animated:YES completion:nil];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = sourceCell ?: self.view;
        sheet.popoverPresentationController.sourceRect = sourceCell ? sourceCell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentTrackPickerForAlbum:(VKSTLocalAlbumFolder *)alb sourceView:(nullable UIView *)sourceView {
    VKSTLocalAlbumTracksViewController *tracksVC = [[VKSTLocalAlbumTracksViewController alloc] initWithAlbum:alb];
    __weak typeof(self) weakSelf = self;
    tracksVC.onSelectFile = ^(NSURL *fileURL, NSString *albumName) {
        typeof(self) s = weakSelf;
        if (!s) return;
        if (s.onPlayLocalFile) s.onPlayLocalFile(fileURL, albumName);
        [s dismissSelf];
    };
    if (self.navigationController) {
        [self.navigationController pushViewController:tracksVC animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:tracksVC];
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.firstObject) {
        [[VKSTMusicLibraryManager shared] setMusicFolderURL:urls.firstObject];
    }
}

@end

#pragma mark - VKSTVKWebLoginViewController

@interface VKSTVKWebLoginViewController : UIViewController <WKNavigationDelegate, WKUIDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, copy, nullable) void (^onLoginFinished)(void);
@end

@implementation VKSTVKWebLoginViewController {
    WKWebView *_webView;
    UIBarButtonItem *_backBtn;
    BOOL _didNotifyFinish;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Вход в VK";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    _backBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.left"] style:UIBarButtonItemStylePlain target:self action:@selector(goBack)];
    _backBtn.enabled = NO;
    self.navigationItem.leftBarButtonItem = _backBtn;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:self action:@selector(doneTapped)];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.websiteDataStore = [WKWebsiteDataStore defaultDataStore];
    cfg.defaultWebpagePreferences.allowsContentJavaScript = YES;
    cfg.defaultWebpagePreferences.preferredContentMode = WKContentModeMobile;
    _webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    _webView.navigationDelegate = self;
    _webView.UIDelegate = self;
    _webView.allowsBackForwardNavigationGestures = YES;
    _webView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_webView];
    [NSLayoutConstraint activateConstraints:@[
        [_webView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_webView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [_webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://vk.com/audio"]]];
}

- (void)dealloc {
    if (_webView) {
        [_webView stopLoading];
        _webView.navigationDelegate = nil;
        _webView.UIDelegate = nil;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.navigationController.presentationController) {
        self.navigationController.presentationController.delegate = self;
    }
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (_didNotifyFinish) return;
    _didNotifyFinish = YES;
    void (^cb)(void) = self.onLoginFinished;
    self.onLoginFinished = nil;
    if (cb) cb();
}

- (void)goBack {
    [_webView goBack];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    _backBtn.enabled = webView.canGoBack;
}

- (void)webView:(WKWebView *)webView
decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
    preferences:(WKWebpagePreferences *)preferences
decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))decisionHandler {
    if (!VKSTIsAllowedWebURL(navigationAction.request.URL, VKSTVKAllowedDomains())) {
        decisionHandler(WKNavigationActionPolicyCancel, preferences);
        return;
    }
    preferences.preferredContentMode = WKContentModeMobile;
    preferences.allowsContentJavaScript = YES;
    decisionHandler(WKNavigationActionPolicyAllow, preferences);
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (!navigationAction.targetFrame && VKSTIsAllowedWebURL(navigationAction.request.URL, VKSTVKAllowedDomains())) {
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

- (void)doneTapped {
    if (_didNotifyFinish) {
        [self dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    _didNotifyFinish = YES;
    void (^cb)(void) = self.onLoginFinished;
    self.onLoginFinished = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

@end

#pragma mark - VKSTMusicMenuViewController

@interface VKSTMusicMenuViewController () <UITextFieldDelegate, WKNavigationDelegate>

@property (nonatomic, strong) WKWebView *hiddenWebView;

@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UIButton *downloadsButton;
@property (nonatomic, strong) UITextField *searchField;
@property (nonatomic, strong) UISegmentedControl *filterControl;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *contentStack;

@property (nonatomic, strong) UIVisualEffectView *miniPlayerView;
@property (nonatomic, strong) UIProgressView *miniProgressView;
@property (nonatomic, strong) UIImageView *miniCoverView;
@property (nonatomic, strong) UILabel *miniTitleLabel;
@property (nonatomic, strong) UILabel *miniArtistLabel;
@property (nonatomic, strong) UIButton *miniPlayPauseBtn;
@property (nonatomic, strong, nullable) UILabel *statusToastLabel;

@property (nonatomic, assign) BOOL isSearching;
@property (nonatomic, assign) BOOL isLoadingAlbum;
@property (nonatomic, assign) BOOL isLoadingArtist;
@property (nonatomic, assign) BOOL hasSearchedOnce;
@property (nonatomic, copy) NSArray<VKSTMusicTrack *> *searchTracks;
@property (nonatomic, copy) NSArray<VKSTMusicPlaylist *> *searchPlaylists;
@property (nonatomic, copy) NSArray<VKSTMusicArtist *> *searchArtists;
@property (nonatomic, strong, nullable) VKSTOpenAlbum *openAlbum;
@property (nonatomic, strong, nullable) VKSTOpenArtist *openArtist;
@property (nonatomic, strong) NSMutableArray<NSString *> *searchHistory;
@property (nonatomic, strong) NSMutableSet<NSString *> *downloadedTrackIds;
@property (nonatomic, strong) NSMutableSet<NSString *> *downloadingTrackIds;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *trackDownloadNameById;
@property (nonatomic, strong) NSMutableSet<NSString *> *downloadedAlbumHrefs;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *cachedTrackURLs;
@property (nonatomic, copy, nullable) NSString *cachedTrackURLUserAgent;
@property (nonatomic, assign) NSUInteger navGeneration;
@property (nonatomic, assign) NSUInteger playRequestGen;

@property (nonatomic, strong, nullable) AVPlayer *nativePlayer;
@property (nonatomic, copy) NSArray<VKSTMusicTrack *> *activeQueue;
@property (nonatomic, assign) NSInteger currentTrackIndex;
@property (nonatomic, copy, nullable) NSString *activeTrackId;
@property (nonatomic, assign) BOOL isTrackPlaying;
@property (nonatomic, strong, nullable) id playerEndObserver;
@property (nonatomic, strong, nullable) id playerTimeObserver;
@property (nonatomic, strong, nullable) id audioInterruptObserver;
@property (nonatomic, strong, nullable) id audioRouteObserver;
@property (nonatomic, assign) BOOL remoteCommandsConfigured;
@property (nonatomic, strong, nullable) id remotePlayTarget;
@property (nonatomic, strong, nullable) id remotePauseTarget;
@property (nonatomic, strong, nullable) id remoteToggleTarget;
@property (nonatomic, strong, nullable) id remoteNextTarget;
@property (nonatomic, strong, nullable) id remotePrevTarget;
@end

@implementation VKSTMusicMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Музыка";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.searchTracks = @[];
    self.searchPlaylists = @[];
    self.searchArtists = @[];
    self.activeQueue = @[];
    self.currentTrackIndex = NSNotFound;
    self.downloadedTrackIds = [NSMutableSet set];
    self.downloadingTrackIds = [NSMutableSet set];
    self.trackDownloadNameById = [NSMutableDictionary dictionary];
    self.downloadedAlbumHrefs = [NSMutableSet set];
    self.cachedTrackURLs = [NSMutableDictionary dictionary];
    self.searchHistory = [NSMutableArray array];
    [self loadAndPruneSearchHistory];

    if (self.navigationController.viewControllers.firstObject == self && self.presentingViewController != nil) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово"
                                                                                  style:UIBarButtonItemStyleDone
                                                                                 target:self
                                                                                 action:@selector(dismissSelf)];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onDownloadProgressChanged) name:VKSTMusicDownloadProgressNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onAppDidEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [self setupUI];
    [self rebuildContent];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
}

- (void)onAppDidEnterBackground {
    if (!self.isTrackPlaying || !self.nativePlayer) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL bgEnabled = ([ud objectForKey:@"vkst_bg_playback_enabled"] == nil) ? YES : [ud boolForKey:@"vkst_bg_playback_enabled"];
    if (!bgEnabled) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if (![session.category isEqualToString:AVAudioSessionCategoryPlayback]) {
        [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
    }
    [session setActive:YES error:nil];
    if (self.nativePlayer.rate < 0.01f) {
        [self.nativePlayer play];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) s = weakSelf;
        if (s && s.isTrackPlaying && s.nativePlayer && s.nativePlayer.rate < 0.01f) {
            AVAudioSession *sess = [AVAudioSession sharedInstance];
            if (![sess.category isEqualToString:AVAudioSessionCategoryPlayback]) {
                [sess setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
            }
            [sess setActive:YES error:nil];
            [s.nativePlayer play];
        }
    });
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_playerTimeObserver && _nativePlayer) [_nativePlayer removeTimeObserver:_playerTimeObserver];
    if (_playerEndObserver) [[NSNotificationCenter defaultCenter] removeObserver:_playerEndObserver];
    if (_audioInterruptObserver) [[NSNotificationCenter defaultCenter] removeObserver:_audioInterruptObserver];
    if (_audioRouteObserver) [[NSNotificationCenter defaultCenter] removeObserver:_audioRouteObserver];
    if (_remoteCommandsConfigured) {
        MPRemoteCommandCenter *c = [MPRemoteCommandCenter sharedCommandCenter];
        if (_remotePlayTarget) [c.playCommand removeTarget:_remotePlayTarget];
        if (_remotePauseTarget) [c.pauseCommand removeTarget:_remotePauseTarget];
        if (_remoteToggleTarget) [c.togglePlayPauseCommand removeTarget:_remoteToggleTarget];
        if (_remoteNextTarget) [c.nextTrackCommand removeTarget:_remoteNextTarget];
        if (_remotePrevTarget) [c.previousTrackCommand removeTarget:_remotePrevTarget];
    }
    if (_hiddenWebView) {
        [_hiddenWebView stopLoading];
        _hiddenWebView.navigationDelegate = nil;
        _hiddenWebView.UIDelegate = nil;
    }
}

- (void)syncTrackDownloadStates {
    if (self.trackDownloadNameById.count == 0) return;
    NSArray<NSDictionary<NSString *, id> *> *items = [VKSTMusicDownloader downloadItems] ?: @[];
    NSMutableDictionary<NSString *, NSString *> *stateByName = [NSMutableDictionary dictionaryWithCapacity:items.count];
    for (NSDictionary *it in items) {
        NSString *dn = [it[@"displayName"] isKindOfClass:[NSString class]] ? it[@"displayName"] : nil;
        NSString *st = [it[@"state"] isKindOfClass:[NSString class]] ? it[@"state"] : nil;
        if (dn.length > 0 && st.length > 0 && !stateByName[dn]) {
            stateByName[dn] = st;
        }
    }
    BOOL changed = NO;
    for (NSString *baseId in [self.trackDownloadNameById allKeys]) {
        NSString *dn = self.trackDownloadNameById[baseId];
        NSString *st = stateByName[dn];
        if ([st isEqualToString:@"completed"]) {
            if (![self.downloadedTrackIds containsObject:baseId]) {
                [self.downloadedTrackIds addObject:baseId];
                changed = YES;
            }
            if ([self.downloadingTrackIds containsObject:baseId]) {
                [self.downloadingTrackIds removeObject:baseId];
                changed = YES;
            }
        } else if ([st isEqualToString:@"downloading"] || [st isEqualToString:@"converting"]) {
            if (![self.downloadingTrackIds containsObject:baseId]) {
                [self.downloadingTrackIds addObject:baseId];
                changed = YES;
            }
        } else if ([st isEqualToString:@"failed"] || [st isEqualToString:@"cancelled"]) {
            if ([self.downloadingTrackIds containsObject:baseId]) {
                [self.downloadingTrackIds removeObject:baseId];
                changed = YES;
            }
            if ([self.downloadedTrackIds containsObject:baseId]) {
                [self.downloadedTrackIds removeObject:baseId];
                changed = YES;
            }
        }
    }
    if (changed && self.isViewLoaded) {
        [self rebuildContent];
    }
}

- (void)onDownloadProgressChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateDownloadsButtonAppearance];
        [self syncTrackDownloadStates];
        if (self.openAlbum != nil) {
            [self rebuildContent];
        }
    });
}

- (void)updateDownloadsButtonAppearance {
    if (!self.downloadsButton) return;
    NSInteger active = [VKSTMusicDownloader activeDownloadCount];
    NSInteger failed = [VKSTMusicDownloader failedDownloadCount];
    if (active > 0) {
        self.downloadsButton.tintColor = [UIColor systemOrangeColor];
    } else if (failed > 0) {
        self.downloadsButton.tintColor = [UIColor systemRedColor];
    } else {
        self.downloadsButton.tintColor = [UIColor systemBlueColor];
    }
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Hidden WKWebView Setup

- (void)ensureHiddenWebViewIfNeeded {
    if (self.hiddenWebView) return;
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.websiteDataStore = [WKWebsiteDataStore defaultDataStore];
    cfg.allowsInlineMediaPlayback = YES;
    cfg.allowsAirPlayForMediaPlayback = YES;
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    cfg.defaultWebpagePreferences.allowsContentJavaScript = YES;
    cfg.defaultWebpagePreferences.preferredContentMode = WKContentModeDesktop;

    WKUserScript *script = [[WKUserScript alloc] initWithSource:VKSTVKMusicBridgeScript()
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                               forMainFrameOnly:YES];
    [cfg.userContentController addUserScript:script];

    self.hiddenWebView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 1, 1) configuration:cfg];
    self.hiddenWebView.customUserAgent = kDesktopUA;
    self.hiddenWebView.alpha = 0.001;
    self.hiddenWebView.userInteractionEnabled = NO;
    self.hiddenWebView.navigationDelegate = self;
    [self.view addSubview:self.hiddenWebView];

    [self.hiddenWebView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://vk.com/audio"]]];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (webView != self.hiddenWebView) return;
    [self.hiddenWebView stopLoading];
    self.hiddenWebView.navigationDelegate = nil;
    [self.hiddenWebView removeFromSuperview];
    self.hiddenWebView = nil;
}

#pragma mark - UI Construction

- (void)setupUI {
    UIStackView *topBar = [[UIStackView alloc] init];
    topBar.axis = UILayoutConstraintAxisHorizontal;
    topBar.spacing = 8;
    topBar.alignment = UIStackViewAlignmentCenter;
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topBar];

    self.backButton = [self makeCircleIconButton:@"chevron.left" tint:[UIColor labelColor] action:@selector(handleBack)];
    self.backButton.accessibilityLabel = @"Назад";
    self.backButton.hidden = YES;
    [topBar addArrangedSubview:self.backButton];

    UIView *searchBox = [[UIView alloc] init];
    searchBox.backgroundColor = [UIColor secondarySystemFillColor];
    searchBox.layer.cornerRadius = 17;
    searchBox.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *mag = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
    mag.tintColor = [UIColor secondaryLabelColor];
    mag.contentMode = UIViewContentModeScaleAspectFit;
    mag.translatesAutoresizingMaskIntoConstraints = NO;

    self.searchField = [[UITextField alloc] init];
    self.searchField.placeholder = @"Треки, альбомы, артисты";
    self.searchField.font = [UIFont systemFontOfSize:15];
    self.searchField.returnKeyType = UIReturnKeySearch;
    self.searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchField.delegate = self;
    self.searchField.translatesAutoresizingMaskIntoConstraints = NO;

    [searchBox addSubview:mag];
    [searchBox addSubview:self.searchField];
    [NSLayoutConstraint activateConstraints:@[
        [searchBox.heightAnchor constraintEqualToConstant:34],
        [mag.leadingAnchor constraintEqualToAnchor:searchBox.leadingAnchor constant:10],
        [mag.centerYAnchor constraintEqualToAnchor:searchBox.centerYAnchor],
        [mag.widthAnchor constraintEqualToConstant:16],
        [mag.heightAnchor constraintEqualToConstant:16],
        [self.searchField.leadingAnchor constraintEqualToAnchor:mag.trailingAnchor constant:6],
        [self.searchField.trailingAnchor constraintEqualToAnchor:searchBox.trailingAnchor constant:-8],
        [self.searchField.topAnchor constraintEqualToAnchor:searchBox.topAnchor],
        [self.searchField.bottomAnchor constraintEqualToAnchor:searchBox.bottomAnchor]
    ]];
    [topBar addArrangedSubview:searchBox];

    UIButton *ymBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    ymBtn.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    ymBtn.layer.cornerRadius = 17;
    ymBtn.accessibilityLabel = @"Яндекс Музыка";
    ymBtn.translatesAutoresizingMaskIntoConstraints = NO;
    VKSTYandexIconView *ymIcon = [[VKSTYandexIconView alloc] initWithSize:24];
    ymIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [ymBtn addSubview:ymIcon];
    [NSLayoutConstraint activateConstraints:@[
        [ymBtn.widthAnchor constraintEqualToConstant:34],
        [ymBtn.heightAnchor constraintEqualToConstant:34],
        [ymIcon.centerXAnchor constraintEqualToAnchor:ymBtn.centerXAnchor],
        [ymIcon.centerYAnchor constraintEqualToAnchor:ymBtn.centerYAnchor],
        [ymIcon.widthAnchor constraintEqualToConstant:24],
        [ymIcon.heightAnchor constraintEqualToConstant:24]
    ]];
    ymBtn.accessibilityLabel = @"Яндекс Музыка";
    [ymBtn addTarget:self action:@selector(openYandexAutoUpload) forControlEvents:UIControlEventTouchUpInside];
    [topBar addArrangedSubview:ymBtn];

    if (!self.embeddedInUnifiedTab) {
        self.downloadsButton = [self makeCircleIconButton:@"arrow.down.circle.fill" tint:[UIColor systemBlueColor] action:@selector(openDownloads)];
        self.downloadsButton.accessibilityLabel = @"Загрузки";
        [topBar addArrangedSubview:self.downloadsButton];
        [self updateDownloadsButtonAppearance];
    }

    UIButton *libBtn = [self makeCircleIconButton:@"folder.fill" tint:[UIColor systemBlueColor] action:@selector(openLocalLibrary)];
    libBtn.accessibilityLabel = @"Папка и файлы";
    [topBar addArrangedSubview:libBtn];

    UIButton *loginBtn = [self makeCircleIconButton:@"person.badge.key.fill" tint:[UIColor secondaryLabelColor] action:@selector(openVKWebLogin)];
    loginBtn.accessibilityLabel = @"Вход в VK";
    [topBar addArrangedSubview:loginBtn];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.scrollView];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(handleRefresh) forControlEvents:UIControlEventValueChanged];
    self.scrollView.refreshControl = self.refreshControl;

    self.contentStack = [[UIStackView alloc] init];
    self.contentStack.axis = UILayoutConstraintAxisVertical;
    self.contentStack.spacing = 14;
    self.contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scrollView addSubview:self.contentStack];

    self.filterControl = [[UISegmentedControl alloc] initWithItems:@[@"Всё", @"Артисты", @"Альбомы", @"Треки"]];
    self.filterControl.selectedSegmentIndex = 0;
    [self.filterControl addTarget:self action:@selector(filterChanged) forControlEvents:UIControlEventValueChanged];

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
    self.miniPlayerView = [[UIVisualEffectView alloc] initWithEffect:blur];
    self.miniPlayerView.layer.cornerRadius = 26;
    self.miniPlayerView.layer.masksToBounds = YES;
    self.miniPlayerView.hidden = YES;
    self.miniPlayerView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.miniPlayerView];

    self.miniProgressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleBar];
    self.miniProgressView.tintColor = [UIColor systemBlueColor];
    self.miniProgressView.trackTintColor = [UIColor clearColor];
    self.miniProgressView.progress = 0.0f;
    self.miniProgressView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.miniPlayerView.contentView addSubview:self.miniProgressView];

    self.miniCoverView = [[UIImageView alloc] init];
    self.miniCoverView.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.18];
    self.miniCoverView.contentMode = UIViewContentModeScaleAspectFill;
    self.miniCoverView.layer.cornerRadius = 10;
    self.miniCoverView.layer.masksToBounds = YES;
    self.miniCoverView.translatesAutoresizingMaskIntoConstraints = NO;

    self.miniTitleLabel = [[UILabel alloc] init];
    self.miniTitleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    self.miniTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.miniArtistLabel = [[UILabel alloc] init];
    self.miniArtistLabel.font = [UIFont systemFontOfSize:11];
    self.miniArtistLabel.textColor = [UIColor secondaryLabelColor];
    self.miniArtistLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    UIStackView *miniText = [[UIStackView alloc] initWithArrangedSubviews:@[self.miniTitleLabel, self.miniArtistLabel]];
    miniText.axis = UILayoutConstraintAxisVertical;
    miniText.spacing = 1;

    UIButton *prevBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [prevBtn setImage:[UIImage systemImageNamed:@"backward.fill"] forState:UIControlStateNormal];
    prevBtn.tintColor = [UIColor labelColor];
    prevBtn.accessibilityLabel = @"Предыдущий трек";
    [prevBtn addTarget:self action:@selector(miniPrevTapped) forControlEvents:UIControlEventTouchUpInside];

    self.miniPlayPauseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.miniPlayPauseBtn setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    self.miniPlayPauseBtn.tintColor = [UIColor labelColor];
    self.miniPlayPauseBtn.accessibilityLabel = @"Воспроизвести или пауза";
    [self.miniPlayPauseBtn addTarget:self action:@selector(miniToggleTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *nextBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [nextBtn setImage:[UIImage systemImageNamed:@"forward.fill"] forState:UIControlStateNormal];
    nextBtn.tintColor = [UIColor labelColor];
    nextBtn.accessibilityLabel = @"Следующий трек";
    [nextBtn addTarget:self action:@selector(miniNextTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *closeCfg = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:closeCfg] forState:UIControlStateNormal];
    closeBtn.tintColor = [UIColor secondaryLabelColor];
    closeBtn.accessibilityLabel = @"Закрыть плеер";
    [closeBtn addTarget:self action:@selector(miniCloseTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *miniStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.miniCoverView, miniText, prevBtn, self.miniPlayPauseBtn, nextBtn, closeBtn]];
    miniStack.axis = UILayoutConstraintAxisHorizontal;
    miniStack.spacing = 4;
    miniStack.alignment = UIStackViewAlignmentCenter;
    miniStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.miniPlayerView.contentView addSubview:miniStack];

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:6],
        [topBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [topBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],

        [self.scrollView.topAnchor constraintEqualToAnchor:topBar.bottomAnchor constant:8],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [self.contentStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:4],
        [self.contentStack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor],
        [self.contentStack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor],
        [self.contentStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-100],

        [self.miniPlayerView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.miniPlayerView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [self.miniPlayerView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],

        [self.miniProgressView.topAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.topAnchor],
        [self.miniProgressView.leadingAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.leadingAnchor],
        [self.miniProgressView.trailingAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.trailingAnchor],
        [self.miniProgressView.heightAnchor constraintEqualToConstant:2],

        [self.miniCoverView.widthAnchor constraintEqualToConstant:42],
        [self.miniCoverView.heightAnchor constraintEqualToConstant:42],
        [prevBtn.widthAnchor constraintEqualToConstant:36],
        [prevBtn.heightAnchor constraintEqualToConstant:36],
        [self.miniPlayPauseBtn.widthAnchor constraintEqualToConstant:40],
        [self.miniPlayPauseBtn.heightAnchor constraintEqualToConstant:40],
        [nextBtn.widthAnchor constraintEqualToConstant:36],
        [nextBtn.heightAnchor constraintEqualToConstant:36],
        [closeBtn.widthAnchor constraintEqualToConstant:32],
        [closeBtn.heightAnchor constraintEqualToConstant:32],

        [miniStack.topAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.topAnchor constant:8],
        [miniStack.bottomAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.bottomAnchor constant:-8],
        [miniStack.leadingAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.leadingAnchor constant:12],
        [miniStack.trailingAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.trailingAnchor constant:-8]
    ]];
}

- (UIButton *)makeCircleIconButton:(NSString *)symbol tint:(UIColor *)tint action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    [btn setImage:[UIImage systemImageNamed:symbol withConfiguration:cfg] forState:UIControlStateNormal];
    btn.tintColor = tint;
    btn.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    btn.layer.cornerRadius = 17;
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [btn.widthAnchor constraintEqualToConstant:34],
        [btn.heightAnchor constraintEqualToConstant:34]
    ]];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

#pragma mark - Search History (Auto-Prunes Daily)

- (void)loadAndPruneSearchHistory {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    double ts = [ud doubleForKey:kSearchHistoryDateKey];
    if (ts > 0 && ![[NSCalendar currentCalendar] isDateInToday:[NSDate dateWithTimeIntervalSince1970:ts]]) {
        [self.searchHistory removeAllObjects];
        [ud removeObjectForKey:kSearchHistoryKey];
        [ud removeObjectForKey:kSearchHistoryDateKey];
        return;
    }
    NSArray *saved = [ud stringArrayForKey:kSearchHistoryKey];
    self.searchHistory = saved ? [saved mutableCopy] : [NSMutableArray array];
}

- (void)recordSearchQuery:(NSString *)query {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;
    NSMutableArray *updated = [NSMutableArray array];
    for (NSString *q in self.searchHistory) {
        if ([q caseInsensitiveCompare:trimmed] != NSOrderedSame) [updated addObject:q];
    }
    [updated insertObject:trimmed atIndex:0];
    if (updated.count > kMaxSearchHistory) {
        [updated removeObjectsInRange:NSMakeRange(kMaxSearchHistory, updated.count - kMaxSearchHistory)];
    }
    self.searchHistory = updated;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:updated forKey:kSearchHistoryKey];
    [ud setDouble:[[NSDate date] timeIntervalSince1970] forKey:kSearchHistoryDateKey];
}

#pragma mark - VK Native API & Fallback Engine

static NSString *VKSTMPercentEncode(NSString *raw) {
    static NSCharacterSet *sAllowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sAllowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [(raw ?: @"") stringByAddingPercentEncodingWithAllowedCharacters:sAllowed] ?: @"";
}

static NSMutableURLRequest *VKSTMCreateInternalRequest(NSURL *url) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 12.0;
    [NSURLProtocol setProperty:@YES forKey:@"vkst_internal_music" inRequest:req];
    return req;
}

static NSString *VKSTMStringVal(id val) {
    if ([val isKindOfClass:[NSString class]]) return (NSString *)val;
    if ([val isKindOfClass:[NSNumber class]]) return [(NSNumber *)val stringValue];
    return @"";
}

static NSString *VKSTMNormalizeHTTPString(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return @"";
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return @"";
    if ([s hasPrefix:@"//"]) s = [@"https:" stringByAppendingString:s];
    NSString *low = s.lowercaseString;
    if ([low hasPrefix:@"https://"] || [low hasPrefix:@"http://"]) return s;
    return @"";
}

static NSString *VKSTMFormatDuration(id secObj) {
    NSInteger sec = 0;
    if ([secObj isKindOfClass:[NSNumber class]]) sec = [(NSNumber *)secObj integerValue];
    else if ([secObj isKindOfClass:[NSString class]]) sec = [(NSString *)secObj integerValue];
    if (sec <= 0) return @"";
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(sec / 60), (long)(sec % 60)];
}

- (nullable NSURL *)bestPhotoURLFromObject:(id)obj {
    if ([obj isKindOfClass:[NSString class]]) {
        NSString *u = VKSTMNormalizeHTTPString((NSString *)obj);
        return u.length > 0 ? [NSURL URLWithString:u] : nil;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSString *bestStr = @"";
        NSInteger bestW = -1;
        for (id item in (NSArray *)obj) {
            if ([item isKindOfClass:[NSDictionary class]]) {
                NSDictionary *d = (NSDictionary *)item;
                NSString *u = VKSTMNormalizeHTTPString(VKSTMStringVal(d[@"url"] ?: d[@"src"]));
                if (u.length == 0) continue;
                NSInteger w = [d[@"width"] respondsToSelector:@selector(integerValue)] ? [d[@"width"] integerValue] : 0;
                if (w > bestW) {
                    bestW = w;
                    bestStr = u;
                }
            } else if ([item isKindOfClass:[NSString class]]) {
                NSString *u = VKSTMNormalizeHTTPString((NSString *)item);
                if (u.length > 0 && bestStr.length == 0) bestStr = u;
            }
        }
        return bestStr.length > 0 ? [NSURL URLWithString:bestStr] : nil;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = (NSDictionary *)obj;
        for (NSString *k in @[@"photo_600", @"photo_300", @"photo_270", @"photo_1200", @"photo_200", @"photo_135", @"photo_68", @"url", @"src"]) {
            NSString *u = VKSTMNormalizeHTTPString(VKSTMStringVal(d[k]));
            if (u.length > 0) return [NSURL URLWithString:u];
        }
    }
    return nil;
}

- (NSString *)extractArtistNameFromDict:(NSDictionary *)d allowSubtitle:(BOOL)allowSubtitle {
    if (![d isKindOfClass:[NSDictionary class]]) return @"";
    NSString *direct = [VKSTMStringVal(d[@"artist"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (direct.length > 0) return direct;
    id ma = [d[@"main_artists"] isKindOfClass:[NSArray class]] ? d[@"main_artists"] : d[@"artists"];
    if ([ma isKindOfClass:[NSArray class]]) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (id a in (NSArray *)ma) {
            if ([a isKindOfClass:[NSDictionary class]]) {
                NSString *n = [VKSTMStringVal(((NSDictionary *)a)[@"name"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (n.length > 0) [names addObject:n];
            }
        }
        if (names.count > 0) return [names componentsJoinedByString:@", "];
    }
    if (allowSubtitle) {
        for (NSString *k in @[@"author_name", @"subtitle", @"description"]) {
            NSString *v = [VKSTMStringVal(d[k]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (v.length > 0 && v.length <= 80) return v;
        }
    }
    return @"";
}

- (void)cacheStreamURL:(NSString *)urlStr forBaseId:(NSString *)baseId fullId:(NSString *)fullId userAgent:(NSString *)usedUA {
    NSString *norm = VKSTMNormalizeHTTPString(urlStr);
    if (norm.length <= 10 || [norm containsString:@"audio_api_unavailable"]) return;
    if (baseId.length > 0) self.cachedTrackURLs[baseId] = norm;
    if (fullId.length > 0) self.cachedTrackURLs[fullId] = norm;
    if (usedUA.length > 0) self.cachedTrackURLUserAgent = usedUA;
}

- (nullable VKSTMusicTrack *)trackFromVKAPIDict:(NSDictionary *)d fallbackCover:(nullable NSURL *)fallbackCover usedUA:(NSString *)usedUA {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    NSString *aid = VKSTMStringVal(d[@"id"]);
    NSString *oid = VKSTMStringVal(d[@"owner_id"]);
    if (aid.length == 0 || oid.length == 0) return nil;
    NSString *baseId = [NSString stringWithFormat:@"%@_%@", oid, aid];
    NSString *accessKey = VKSTMStringVal(d[@"access_key"]);
    NSString *fullId = accessKey.length > 0 ? [NSString stringWithFormat:@"%@_%@", baseId, accessKey] : baseId;
    NSString *rawTitle = [VKSTMStringVal(d[@"title"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *rawSub = [VKSTMStringVal(d[@"subtitle"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *title = rawTitle.length > 0 ? rawTitle : @"Трек";
    if (rawSub.length > 0 && [title rangeOfString:rawSub options:NSCaseInsensitiveSearch].location == NSNotFound) {
        title = [NSString stringWithFormat:@"%@ (%@)", title, rawSub];
    }
    NSURL *cover = nil;
    if ([d[@"album"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *alb = (NSDictionary *)d[@"album"];
        cover = [self bestPhotoURLFromObject:(alb[@"thumb"] ?: alb[@"photo"])];
    }
    if (!cover) cover = [self bestPhotoURLFromObject:d[@"photo"]] ?: fallbackCover;

    VKSTMusicTrack *t = [[VKSTMusicTrack alloc] init];
    t.baseId = baseId;
    t.fullId = fullId;
    t.title = title;
    t.artist = [self extractArtistNameFromDict:d allowSubtitle:NO];
    t.duration = VKSTMFormatDuration(d[@"duration"]);
    t.coverURL = cover;

    NSString *streamUrl = VKSTMStringVal(d[@"url"]);
    if (streamUrl.length > 0) {
        [self cacheStreamURL:streamUrl forBaseId:baseId fullId:fullId userAgent:usedUA];
    }
    return t;
}

- (nullable VKSTMusicPlaylist *)playlistFromVKAPIDict:(NSDictionary *)d {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    NSString *pid = VKSTMStringVal(d[@"id"]);
    NSString *oid = VKSTMStringVal(d[@"owner_id"]);
    if (pid.length == 0 || oid.length == 0) return nil;
    NSString *accessKey = VKSTMStringVal(d[@"access_key"]);
    NSString *href = accessKey.length > 0
        ? [NSString stringWithFormat:@"/music/playlist/%@_%@_%@", oid, pid, accessKey]
        : [NSString stringWithFormat:@"/music/playlist/%@_%@", oid, pid];
    NSString *title = [VKSTMStringVal(d[@"title"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (title.length == 0) title = @"Альбом";
    id thumbsObj = d[@"photo"];
    if (!thumbsObj && [d[@"thumbs"] isKindOfClass:[NSArray class]]) {
        thumbsObj = [(NSArray *)d[@"thumbs"] firstObject];
    }
    VKSTMusicPlaylist *pl = [[VKSTMusicPlaylist alloc] init];
    pl.title = title;
    pl.subtitle = [self extractArtistNameFromDict:d allowSubtitle:YES];
    pl.href = href;
    pl.coverURL = [self bestPhotoURLFromObject:thumbsObj];
    return pl;
}

- (NSArray<VKSTMusicArtist *> *)artistsFromCatalogResponse:(NSDictionary *)resp orderedIds:(NSArray<NSString *> *)orderedIds {
    NSMutableArray<VKSTMusicArtist *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seenNames = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSDictionary *> *byId = [NSMutableDictionary dictionary];
    NSArray *rawArtists = [resp[@"artists"] isKindOfClass:[NSArray class]] ? resp[@"artists"] : nil;
    for (id item in rawArtists) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *aid = VKSTMStringVal(((NSDictionary *)item)[@"id"]);
        if (aid.length > 0) byId[aid] = (NSDictionary *)item;
    }

    void (^addArtistDict)(NSDictionary *) = ^(NSDictionary *d) {
        if (![d isKindOfClass:[NSDictionary class]]) return;
        NSString *name = [VKSTMStringVal(d[@"name"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length == 0) return;
        NSString *nameKey = name.lowercaseString;
        if ([seenNames containsObject:nameKey]) return;
        NSString *aid = VKSTMStringVal(d[@"id"]);
        NSString *dom = VKSTMStringVal(d[@"domain"]);
        NSString *href = nil;
        if (dom.length > 0 && aid.length > 0) href = [NSString stringWithFormat:@"/artist/%@?artist_id=%@", dom, VKSTMPercentEncode(aid)];
        else if (dom.length > 0) href = [NSString stringWithFormat:@"/artist/%@", dom];
        else if (aid.length > 0) href = [NSString stringWithFormat:@"/artist/%@?artist_id=%@", VKSTMPercentEncode(aid), VKSTMPercentEncode(aid)];
        if (href.length == 0) return;
        [seenNames addObject:nameKey];
        VKSTMusicArtist *art = [[VKSTMusicArtist alloc] init];
        art.name = name;
        art.href = href;
        art.photoURL = [self bestPhotoURLFromObject:d[@"photo"]];
        [out addObject:art];
    };

    for (NSString *aid in orderedIds) {
        if (byId[aid]) addArtistDict(byId[aid]);
    }
    for (id item in rawArtists) {
        addArtistDict(item);
    }

    NSArray *links = [resp[@"links"] isKindOfClass:[NSArray class]] ? resp[@"links"] : nil;
    for (id item in links) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *lk = (NSDictionary *)item;
        NSString *urlStr = VKSTMStringVal(lk[@"url"]);
        NSString *ctype = [lk[@"meta"] isKindOfClass:[NSDictionary class]] ? VKSTMStringVal(lk[@"meta"][@"content_type"]) : @"";
        if (![urlStr containsString:@"/artist/"] && ![ctype isEqualToString:@"artist"]) continue;
        NSString *name = [VKSTMStringVal(lk[@"title"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length == 0 || [seenNames containsObject:name.lowercaseString]) continue;
        NSURL *u = [NSURL URLWithString:urlStr];
        NSString *path = u.path.length > 0 ? u.path : urlStr;
        if (![path hasPrefix:@"/artist/"]) {
            NSRange r = [path rangeOfString:@"/artist/"];
            if (r.location == NSNotFound) continue;
            path = [path substringFromIndex:r.location];
        }
        [seenNames addObject:name.lowercaseString];
        VKSTMusicArtist *art = [[VKSTMusicArtist alloc] init];
        art.name = name;
        art.href = path;
        art.photoURL = [self bestPhotoURLFromObject:lk[@"image"]];
        [out addObject:art];
    }
    return out;
}

- (void)extractOrderedCatalogBlockIds:(NSDictionary *)resp
                            audioIds:(NSMutableArray<NSString *> *)audioIds
                         playlistIds:(NSMutableArray<NSString *> *)playlistIds
                           artistIds:(NSMutableArray<NSString *> *)artistIds {
    NSMutableArray *blocks = [NSMutableArray array];
    if ([resp[@"section"] isKindOfClass:[NSDictionary class]] && [resp[@"section"][@"blocks"] isKindOfClass:[NSArray class]]) {
        [blocks addObjectsFromArray:resp[@"section"][@"blocks"]];
    }
    if ([resp[@"catalog"] isKindOfClass:[NSDictionary class]] && [resp[@"catalog"][@"sections"] isKindOfClass:[NSArray class]]) {
        for (id sec in (NSArray *)resp[@"catalog"][@"sections"]) {
            if ([sec isKindOfClass:[NSDictionary class]] && [sec[@"blocks"] isKindOfClass:[NSArray class]]) {
                [blocks addObjectsFromArray:sec[@"blocks"]];
            }
        }
    }
    for (id blk in blocks) {
        if (![blk isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *b = (NSDictionary *)blk;
        if ([b[@"audios_ids"] isKindOfClass:[NSArray class]]) {
            for (id x in (NSArray *)b[@"audios_ids"]) {
                NSString *s = VKSTMStringVal(x);
                if (s.length > 0) [audioIds addObject:s];
            }
        }
        if ([b[@"playlists_ids"] isKindOfClass:[NSArray class]]) {
            for (id x in (NSArray *)b[@"playlists_ids"]) {
                NSString *s = VKSTMStringVal(x);
                if (s.length > 0) [playlistIds addObject:s];
            }
        }
        if ([b[@"artists_ids"] isKindOfClass:[NSArray class]]) {
            for (id x in (NSArray *)b[@"artists_ids"]) {
                NSString *s = VKSTMStringVal(x);
                if (s.length > 0) [artistIds addObject:s];
            }
        }
    }
}

- (void)performVKAPIMethod:(NSString *)method
                    params:(NSDictionary<NSString *, NSString *> *)params
                completion:(void (^)(id _Nullable responseObj, NSString * _Nullable usedUA))completion {
    NSDictionary<NSString *, NSString *> *sess = VKSTCopyVKAPISessionParams();
    NSString *token = sess[@"token"];
    NSString *authHdr = sess[@"auth"];
    if (token.length == 0 && authHdr.length == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, nil);
        });
        return;
    }
    NSString *host = sess[@"host"].length > 0 ? sess[@"host"] : @"api.vk.ru";
    NSString *ua = sess[@"ua"].length > 0 ? sess[@"ua"] : kDesktopUA;
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/method/%@", host, method]];
    if (!url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, nil);
        });
        return;
    }
    NSMutableURLRequest *req = VKSTMCreateInternalRequest(url);
    req.HTTPMethod = @"POST";
    [req setValue:@"application/x-www-form-urlencoded; charset=UTF-8" forHTTPHeaderField:@"Content-Type"];
    [req setValue:ua forHTTPHeaderField:@"User-Agent"];
    if (authHdr.length > 0 && token.length == 0) {
        [req setValue:authHdr forHTTPHeaderField:@"Authorization"];
    }

    NSMutableDictionary<NSString *, NSString *> *bodyDict = [NSMutableDictionary dictionaryWithDictionary:(params ?: @{})];
    if (!bodyDict[@"v"]) bodyDict[@"v"] = sess[@"v"].length > 0 ? sess[@"v"] : @"5.199";
    if (!bodyDict[@"lang"]) bodyDict[@"lang"] = sess[@"lang"].length > 0 ? sess[@"lang"] : @"ru";
    if (token.length > 0) bodyDict[@"access_token"] = token;

    NSMutableArray<NSString *> *pairs = [NSMutableArray arrayWithCapacity:bodyDict.count];
    for (NSString *k in bodyDict) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", VKSTMPercentEncode(k), VKSTMPercentEncode(bodyDict[k])]];
    }
    req.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        id parsedResp = nil;
        if (!err && data.length > 0) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json isKindOfClass:[NSDictionary class]]) {
                if ([json[@"error"] isKindOfClass:[NSDictionary class]]) {
                    NSInteger errCode = [json[@"error"][@"error_code"] integerValue];
                    if (errCode == 5) {
                        VKSTClearVKAPISessionParams();
                    }
                } else if (json[@"response"] != nil) {
                    parsedResp = json[@"response"];
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(parsedResp, parsedResp ? ua : nil);
        });
    }];
    [task resume];
}

- (void)fetchSearchCatalogViaWebFallback:(NSString *)query completion:(void (^)(NSDictionary * _Nullable result))completion {
    [self ensureHiddenWebViewIfNeeded];
    __weak typeof(self) weakSelf = self;
    void (^runBridgeSearch)(void) = ^{
        typeof(self) s = weakSelf;
        if (!s || !s.hiddenWebView) {
            if (completion) completion(nil);
            return;
        }
        [s.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmFetchSearchCatalog === 'function') ? await window.__vkmFetchSearchCatalog(q) : null;"
                                   arguments:@{@"q": query ?: @""}
                                     inFrame:nil
                              inContentWorld:[WKContentWorld pageWorld]
                           completionHandler:^(id result, NSError *error) {
            if (completion) completion([result isKindOfClass:[NSDictionary class]] ? (NSDictionary *)result : nil);
        }];
    };

    WKHTTPCookieStore *cookieStore = self.hiddenWebView.configuration.websiteDataStore.httpCookieStore;
    if (!cookieStore) {
        runBridgeSearch();
        return;
    }
    [cookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
        NSMutableArray<NSString *> *cookiePairs = [NSMutableArray array];
        for (NSHTTPCookie *c in cookies) {
            NSString *dom = c.domain.lowercaseString ?: @"";
            if ([dom containsString:@"vk.com"] || [dom containsString:@"vk.ru"]) {
                [cookiePairs addObject:[NSString stringWithFormat:@"%@=%@", c.name, c.value]];
            }
        }
        if (cookiePairs.count == 0) {
            dispatch_async(dispatch_get_main_queue(), runBridgeSearch);
            return;
        }
        NSURL *mobileURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://m.vk.com/audio?q=%@", VKSTMPercentEncode(query)]];
        if (!mobileURL) {
            dispatch_async(dispatch_get_main_queue(), runBridgeSearch);
            return;
        }
        NSMutableURLRequest *req = VKSTMCreateInternalRequest(mobileURL);
        [req setValue:[cookiePairs componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
        [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1" forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"ru-RU,ru;q=0.9,en;q=0.8" forHTTPHeaderField:@"Accept-Language"];

        [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSString *html = nil;
            if (!err && data.length > 200) {
                NSStringEncoding enc = NSUTF8StringEncoding;
                if (resp.textEncodingName.length > 0) {
                    CFStringEncoding cfEnc = CFStringConvertIANACharSetNameToEncoding((__bridge CFStringRef)resp.textEncodingName);
                    if (cfEnc != kCFStringEncodingInvalidId) {
                        enc = CFStringConvertEncodingToNSStringEncoding(cfEnc);
                    }
                }
                html = [[NSString alloc] initWithData:data encoding:enc] ?: [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) s = weakSelf;
                if (!s || html.length < 200 || !s.hiddenWebView) {
                    runBridgeSearch();
                    return;
                }
                [s.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmParseCatalogHTML === 'function') ? window.__vkmParseCatalogHTML(html) : null;"
                                           arguments:@{@"html": html}
                                             inFrame:nil
                                      inContentWorld:[WKContentWorld pageWorld]
                                   completionHandler:^(id result, NSError *jsErr) {
                    NSDictionary *dict = [result isKindOfClass:[NSDictionary class]] ? (NSDictionary *)result : nil;
                    NSArray *tr = [dict[@"tracks"] isKindOfClass:[NSArray class]] ? dict[@"tracks"] : @[];
                    NSArray *pl = [dict[@"playlists"] isKindOfClass:[NSArray class]] ? dict[@"playlists"] : @[];
                    NSArray *ar = [dict[@"artists"] isKindOfClass:[NSArray class]] ? dict[@"artists"] : @[];
                    if (tr.count > 0 || pl.count > 0 || ar.count > 0) {
                        if (completion) completion(dict);
                    } else {
                        runBridgeSearch();
                    }
                }];
            });
        }] resume];
    }];
}

- (void)resolveStreamURLsForTrackIds:(NSArray<NSString *> *)trackIds
                        preferCached:(BOOL)preferCached
                          completion:(void (^)(NSDictionary<NSString *, NSString *> *urlMap, NSString *userAgent))completion {
    if (trackIds.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(@{}, kDesktopUA);
        });
        return;
    }
    NSMutableDictionary<NSString *, NSString *> *resolved = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    BOOL usedNativeCache = NO;
    for (NSString *tid in trackIds) {
        if (tid.length == 0) continue;
        NSString *cached = preferCached ? self.cachedTrackURLs[tid] : nil;
        if (cached.length > 0) {
            resolved[tid] = cached;
            usedNativeCache = YES;
        } else {
            [missing addObject:tid];
        }
    }
    if (missing.count == 0) {
        NSString *ua = (usedNativeCache && self.cachedTrackURLUserAgent.length > 0) ? self.cachedTrackURLUserAgent : kDesktopUA;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(resolved, ua);
        });
        return;
    }

    __weak typeof(self) weakSelf = self;
    void (^fallbackToWebJS)(NSArray<NSString *> *, NSString *) = ^(NSArray<NSString *> *webIds, NSString *nativeUA) {
        typeof(self) s = weakSelf;
        if (!s || webIds.count == 0) {
            if (completion) completion(resolved, nativeUA ?: kDesktopUA);
            return;
        }
        [s ensureHiddenWebViewIfNeeded];
        [s.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmResolveAudioURLs === 'function') ? await window.__vkmResolveAudioURLs(ids) : {};"
                                   arguments:@{@"ids": webIds}
                                     inFrame:nil
                              inContentWorld:[WKContentWorld pageWorld]
                           completionHandler:^(id result, NSError *error) {
            BOOL addedFromWeb = NO;
            if ([result isKindOfClass:[NSDictionary class]]) {
                NSDictionary *map = (NSDictionary *)result;
                for (NSString *k in map) {
                    NSString *val = VKSTMStringVal(map[k]);
                    NSString *norm = VKSTMNormalizeHTTPString(val);
                    if (norm.length > 0) {
                        resolved[k] = norm;
                        addedFromWeb = YES;
                    }
                }
            }
            NSString *finalUA = (!usedNativeCache && nativeUA.length == 0 && addedFromWeb) ? kDesktopUA : (nativeUA ?: self.cachedTrackURLUserAgent ?: kDesktopUA);
            if (completion) completion(resolved, finalUA);
        }];
    };

    [self performVKAPIMethod:@"audio.getById" params:@{@"audios": [missing componentsJoinedByString:@","]} completion:^(id responseObj, NSString *usedUA) {
        typeof(self) s = weakSelf;
        if (!s) return;
        NSArray *items = nil;
        if ([responseObj isKindOfClass:[NSArray class]]) items = (NSArray *)responseObj;
        else if ([responseObj isKindOfClass:[NSDictionary class]] && [responseObj[@"items"] isKindOfClass:[NSArray class]]) items = responseObj[@"items"];

        for (id item in items) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *d = (NSDictionary *)item;
            NSString *aid = VKSTMStringVal(d[@"id"]);
            NSString *oid = VKSTMStringVal(d[@"owner_id"]);
            NSString *rawUrl = VKSTMNormalizeHTTPString(VKSTMStringVal(d[@"url"]));
            if (aid.length == 0 || oid.length == 0 || rawUrl.length == 0 || [rawUrl containsString:@"audio_api_unavailable"]) continue;
            NSString *baseId = [NSString stringWithFormat:@"%@_%@", oid, aid];
            NSString *accessKey = VKSTMStringVal(d[@"access_key"]);
            NSString *fullId = accessKey.length > 0 ? [NSString stringWithFormat:@"%@_%@", baseId, accessKey] : baseId;
            [s cacheStreamURL:rawUrl forBaseId:baseId fullId:fullId userAgent:usedUA];
            resolved[baseId] = rawUrl;
            resolved[fullId] = rawUrl;
        }
        NSMutableArray<NSString *> *stillMissing = [NSMutableArray array];
        for (NSString *tid in missing) {
            NSString *basePart = [[tid componentsSeparatedByString:@"_"] count] >= 2
                ? [NSString stringWithFormat:@"%@_%@", [tid componentsSeparatedByString:@"_"][0], [tid componentsSeparatedByString:@"_"][1]]
                : tid;
            NSString *hit = resolved[tid] ?: resolved[basePart];
            if (hit.length > 0) resolved[tid] = hit;
            else [stillMissing addObject:tid];
        }
        if (stillMissing.count == 0) {
            if (completion) completion(resolved, usedUA ?: kDesktopUA);
        } else {
            fallbackToWebJS(stillMissing, usedUA);
        }
    }];
}

#pragma mark - Actions

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    NSString *q = [textField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (q.length > 0) [self searchMusic:q];
    return YES;
}

- (void)filterChanged {
    [self rebuildContent];
}

- (void)handleBack {
    [self.searchField resignFirstResponder];
    self.navGeneration += 1;
    if (self.openAlbum) {
        self.openAlbum = nil;
        self.isLoadingAlbum = NO;
    } else if (self.openArtist) {
        self.openArtist = nil;
        self.isLoadingArtist = NO;
    }
    [self rebuildContent];
}

- (void)handleRefresh {
    if (self.openAlbum) {
        VKSTMusicPlaylist *pl = [[VKSTMusicPlaylist alloc] init];
        pl.title = self.openAlbum.title;
        pl.subtitle = self.openAlbum.artist;
        pl.href = self.openAlbum.href;
        pl.coverURL = self.openAlbum.coverURL;
        [self openAlbumPlaylist:pl];
    } else if (self.openArtist) {
        VKSTMusicArtist *art = [[VKSTMusicArtist alloc] init];
        art.name = self.openArtist.name;
        art.href = self.openArtist.href;
        art.photoURL = self.openArtist.photoURL;
        [self openArtistProfile:art];
    } else {
        NSString *q = [self.searchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (q.length > 0) [self searchMusic:q];
        else [self.refreshControl endRefreshing];
    }
}

- (void)openYandexAutoUpload {
    VKSTYandexAutoUploadViewController *vc = [[VKSTYandexAutoUploadViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openDownloads {
    VKSTDownloadsViewController *vc = [[VKSTDownloadsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openLocalLibrary {
    VKSTLocalLibraryViewController *vc = [[VKSTLocalLibraryViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    vc.onPlayLocalFile = ^(NSURL *fileURL, NSString *albumName) {
        [weakSelf playLocalFileURL:fileURL albumName:albumName];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openVKWebLogin {
    VKSTVKWebLoginViewController *vc = [[VKSTVKWebLoginViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    vc.onLoginFinished = ^{
        [weakSelf ensureHiddenWebViewIfNeeded];
        [weakSelf.hiddenWebView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://vk.com/audio"]]];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - JS Catalog Calls

- (NSArray<VKSTMusicTrack *> *)parseTracks:(NSArray *)raw {
    if (![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<VKSTMusicTrack *> *out = [NSMutableArray array];
    for (NSDictionary *t in raw) {
        if (![t isKindOfClass:[NSDictionary class]]) continue;
        NSString *baseId = [t[@"baseId"] isKindOfClass:[NSString class]] ? t[@"baseId"] : @"";
        if (baseId.length == 0) continue;
        VKSTMusicTrack *item = [[VKSTMusicTrack alloc] init];
        item.baseId = baseId;
        item.fullId = [t[@"fullId"] isKindOfClass:[NSString class]] ? t[@"fullId"] : baseId;
        item.title = [t[@"title"] isKindOfClass:[NSString class]] ? t[@"title"] : @"Трек";
        item.artist = [t[@"artist"] isKindOfClass:[NSString class]] ? t[@"artist"] : @"";
        item.duration = [t[@"duration"] isKindOfClass:[NSString class]] ? t[@"duration"] : @"";
        NSString *cov = [t[@"coverURL"] isKindOfClass:[NSString class]] ? t[@"coverURL"] : @"";
        item.coverURL = cov.length > 0 ? [NSURL URLWithString:cov] : nil;
        [out addObject:item];
    }
    return out;
}

- (NSArray<VKSTMusicPlaylist *> *)parsePlaylists:(NSArray *)raw {
    if (![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<VKSTMusicPlaylist *> *out = [NSMutableArray array];
    for (NSDictionary *p in raw) {
        if (![p isKindOfClass:[NSDictionary class]]) continue;
        NSString *href = [p[@"href"] isKindOfClass:[NSString class]] ? p[@"href"] : @"";
        NSString *title = [p[@"title"] isKindOfClass:[NSString class]] ? p[@"title"] : @"";
        if (href.length == 0 || title.length == 0) continue;
        VKSTMusicPlaylist *pl = [[VKSTMusicPlaylist alloc] init];
        pl.href = href;
        pl.title = title;
        pl.subtitle = [p[@"subtitle"] isKindOfClass:[NSString class]] ? p[@"subtitle"] : @"";
        NSString *cov = [p[@"coverURL"] isKindOfClass:[NSString class]] ? p[@"coverURL"] : @"";
        pl.coverURL = cov.length > 0 ? [NSURL URLWithString:cov] : nil;
        [out addObject:pl];
    }
    return out;
}

- (NSArray<VKSTMusicArtist *> *)parseArtists:(NSArray *)raw {
    if (![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<VKSTMusicArtist *> *out = [NSMutableArray array];
    for (NSDictionary *a in raw) {
        if (![a isKindOfClass:[NSDictionary class]]) continue;
        NSString *href = [a[@"href"] isKindOfClass:[NSString class]] ? a[@"href"] : @"";
        NSString *name = [a[@"name"] isKindOfClass:[NSString class]] ? a[@"name"] : @"";
        if (href.length == 0 || name.length == 0) continue;
        VKSTMusicArtist *art = [[VKSTMusicArtist alloc] init];
        art.href = href;
        art.name = name;
        NSString *ph = [a[@"photoURL"] isKindOfClass:[NSString class]] ? a[@"photoURL"] : @"";
        art.photoURL = ph.length > 0 ? [NSURL URLWithString:ph] : nil;
        [out addObject:art];
    }
    return out;
}

- (void)searchMusic:(NSString *)query {
    [self recordSearchQuery:query];
    self.navGeneration += 1;
    NSUInteger gen = self.navGeneration;
    self.openAlbum = nil;
    self.openArtist = nil;
    self.isSearching = YES;
    self.hasSearchedOnce = YES;
    self.searchTracks = @[];
    self.searchPlaylists = @[];
    self.searchArtists = @[];
    [self rebuildContent];

    __weak typeof(self) weakSelf = self;
    void (^applyWebResult)(NSDictionary *) = ^(NSDictionary *dict) {
        typeof(self) s = weakSelf;
        if (!s || s.navGeneration != gen) return;
        s.isSearching = NO;
        [s.refreshControl endRefreshing];
        if ([dict isKindOfClass:[NSDictionary class]]) {
            s.searchTracks = [s parseTracks:dict[@"tracks"]];
            s.searchPlaylists = [s parsePlaylists:dict[@"playlists"]];
            s.searchArtists = [s parseArtists:dict[@"artists"]];
        }
        [s rebuildContent];
    };

    NSDictionary<NSString *, NSString *> *sess = VKSTCopyVKAPISessionParams();
    if (sess[@"token"].length == 0 && sess[@"auth"].length == 0) {
        [self fetchSearchCatalogViaWebFallback:query completion:applyWebResult];
        return;
    }

    dispatch_group_t grp = dispatch_group_create();
    __block id catResp = nil;
    __block id audioResp = nil;
    __block NSString *apiUA = nil;

    dispatch_group_enter(grp);
    [self performVKAPIMethod:@"catalog.getAudioSearch"
                      params:@{@"query": query ?: @"", @"need_blocks": @"1", @"extended": @"1", @"context": @"search"}
                  completion:^(id responseObj, NSString *usedUA) {
        catResp = responseObj;
        if (usedUA.length > 0) apiUA = usedUA;
        dispatch_group_leave(grp);
    }];

    dispatch_group_enter(grp);
    [self performVKAPIMethod:@"audio.search"
                      params:@{@"q": query ?: @"", @"count": @"60", @"auto_complete": @"1", @"sort": @"2"}
                  completion:^(id responseObj, NSString *usedUA) {
        audioResp = responseObj;
        if (usedUA.length > 0) apiUA = usedUA;
        dispatch_group_leave(grp);
    }];

    dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
        typeof(self) s = weakSelf;
        if (!s || s.navGeneration != gen) return;
        if (catResp == nil && audioResp == nil) {
            [s fetchSearchCatalogViaWebFallback:query completion:applyWebResult];
            return;
        }
        s.isSearching = NO;
        [s.refreshControl endRefreshing];

        NSMutableArray<NSString *> *ordAudioIds = [NSMutableArray array];
        NSMutableArray<NSString *> *ordPlIds = [NSMutableArray array];
        NSMutableArray<NSString *> *ordArtIds = [NSMutableArray array];
        NSDictionary *catDict = [catResp isKindOfClass:[NSDictionary class]] ? (NSDictionary *)catResp : nil;
        if (catDict) {
            [s extractOrderedCatalogBlockIds:catDict audioIds:ordAudioIds playlistIds:ordPlIds artistIds:ordArtIds];
            s.searchArtists = [s artistsFromCatalogResponse:catDict orderedIds:ordArtIds];

            NSMutableDictionary<NSString *, NSDictionary *> *plById = [NSMutableDictionary dictionary];
            NSArray *rawPls = [catDict[@"playlists"] isKindOfClass:[NSArray class]] ? catDict[@"playlists"] : nil;
            for (id p in rawPls) {
                if (![p isKindOfClass:[NSDictionary class]]) continue;
                NSString *key = [NSString stringWithFormat:@"%@_%@", VKSTMStringVal(p[@"owner_id"]), VKSTMStringVal(p[@"id"])];
                plById[key] = (NSDictionary *)p;
            }
            NSMutableArray<VKSTMusicPlaylist *> *pls = [NSMutableArray array];
            NSMutableSet<NSString *> *seenPl = [NSMutableSet set];
            for (NSString *pid in ordPlIds) {
                NSArray<NSString *> *parts = [pid componentsSeparatedByString:@"_"];
                NSString *baseKey = parts.count >= 2 ? [NSString stringWithFormat:@"%@_%@", parts[0], parts[1]] : pid;
                NSDictionary *d = plById[baseKey];
                if (d && ![seenPl containsObject:baseKey]) {
                    VKSTMusicPlaylist *pl = [s playlistFromVKAPIDict:d];
                    if (pl) { [pls addObject:pl]; [seenPl addObject:baseKey]; }
                }
            }
            for (id p in rawPls) {
                if (![p isKindOfClass:[NSDictionary class]]) continue;
                NSString *baseKey = [NSString stringWithFormat:@"%@_%@", VKSTMStringVal(p[@"owner_id"]), VKSTMStringVal(p[@"id"])];
                if (![seenPl containsObject:baseKey]) {
                    VKSTMusicPlaylist *pl = [s playlistFromVKAPIDict:(NSDictionary *)p];
                    if (pl) { [pls addObject:pl]; [seenPl addObject:baseKey]; }
                }
            }
            s.searchPlaylists = pls;
        }

        NSMutableArray<VKSTMusicTrack *> *tracks = [NSMutableArray array];
        NSMutableSet<NSString *> *seenTracks = [NSMutableSet set];
        void (^addTrackDict)(NSDictionary *) = ^(NSDictionary *d) {
            VKSTMusicTrack *t = [s trackFromVKAPIDict:d fallbackCover:nil usedUA:apiUA];
            if (t && ![seenTracks containsObject:t.baseId]) {
                [seenTracks addObject:t.baseId];
                [tracks addObject:t];
            }
        };

        if (catDict && [catDict[@"audios"] isKindOfClass:[NSArray class]]) {
            NSMutableDictionary<NSString *, NSDictionary *> *audById = [NSMutableDictionary dictionary];
            for (id a in (NSArray *)catDict[@"audios"]) {
                if (![a isKindOfClass:[NSDictionary class]]) continue;
                NSString *key = [NSString stringWithFormat:@"%@_%@", VKSTMStringVal(a[@"owner_id"]), VKSTMStringVal(a[@"id"])];
                audById[key] = (NSDictionary *)a;
            }
            for (NSString *aid in ordAudioIds) {
                NSArray<NSString *> *parts = [aid componentsSeparatedByString:@"_"];
                NSString *baseKey = parts.count >= 2 ? [NSString stringWithFormat:@"%@_%@", parts[0], parts[1]] : aid;
                if (audById[baseKey]) addTrackDict(audById[baseKey]);
            }
            for (id a in (NSArray *)catDict[@"audios"]) {
                if ([a isKindOfClass:[NSDictionary class]]) addTrackDict((NSDictionary *)a);
            }
        }
        if ([audioResp isKindOfClass:[NSDictionary class]] && [audioResp[@"items"] isKindOfClass:[NSArray class]]) {
            for (id a in (NSArray *)audioResp[@"items"]) {
                if ([a isKindOfClass:[NSDictionary class]]) addTrackDict((NSDictionary *)a);
            }
        }
        s.searchTracks = tracks;
        [s rebuildContent];
    });
}

- (void)openArtistProfile:(VKSTMusicArtist *)artist {
    self.navGeneration += 1;
    NSUInteger gen = self.navGeneration;
    self.openAlbum = nil;
    self.isLoadingArtist = YES;
    VKSTOpenArtist *stub = [[VKSTOpenArtist alloc] init];
    stub.name = artist.name;
    stub.href = artist.href;
    stub.photoURL = artist.photoURL;
    stub.albums = @[];
    stub.tracks = @[];
    self.openArtist = stub;
    [self rebuildContent];

    NSString *artistIdOrSlug = nil;
    NSString *cleanWebHref = artist.href ?: @"";
    NSRange qRange = [cleanWebHref rangeOfString:@"?"];
    if (qRange.location != NSNotFound) {
        NSURLComponents *comp = [NSURLComponents componentsWithString:cleanWebHref];
        for (NSURLQueryItem *qi in comp.queryItems) {
            if ([qi.name isEqualToString:@"artist_id"] && qi.value.length > 0) {
                artistIdOrSlug = qi.value;
                break;
            }
        }
        cleanWebHref = [cleanWebHref substringToIndex:qRange.location];
    }
    if (artistIdOrSlug.length == 0 && [cleanWebHref containsString:@"/artist/"]) {
        artistIdOrSlug = [[cleanWebHref lastPathComponent] stringByRemovingPercentEncoding] ?: [cleanWebHref lastPathComponent];
    }

    __weak typeof(self) weakSelf = self;
    void (^runWebArtistFallback)(void) = ^{
        typeof(self) s = weakSelf;
        if (!s || s.navGeneration != gen) return;
        [s ensureHiddenWebViewIfNeeded];
        [s.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmFetchArtist === 'function') ? await window.__vkmFetchArtist(href, name) : null;"
                                   arguments:@{@"href": cleanWebHref ?: @"", @"name": artist.name ?: @""}
                                     inFrame:nil
                              inContentWorld:[WKContentWorld pageWorld]
                           completionHandler:^(id result, NSError *error) {
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.navGeneration != gen) return;
            strongSelf.isLoadingArtist = NO;
            [strongSelf.refreshControl endRefreshing];
            if ([result isKindOfClass:[NSDictionary class]]) {
                NSDictionary *dict = (NSDictionary *)result;
                VKSTOpenArtist *loaded = [[VKSTOpenArtist alloc] init];
                loaded.name = artist.name.length > 0 ? artist.name : ([dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Исполнитель");
                loaded.href = artist.href;
                NSString *ph = [dict[@"photoURL"] isKindOfClass:[NSString class]] ? dict[@"photoURL"] : @"";
                loaded.photoURL = artist.photoURL ?: (ph.length > 0 ? [NSURL URLWithString:ph] : nil);
                loaded.albums = [strongSelf parsePlaylists:dict[@"albums"]];
                loaded.tracks = [strongSelf parseTracks:dict[@"tracks"]];
                strongSelf.openArtist = loaded;
            }
            [strongSelf rebuildContent];
        }];
    };

    NSDictionary<NSString *, NSString *> *sess = VKSTCopyVKAPISessionParams();
    if (artistIdOrSlug.length == 0 || (sess[@"token"].length == 0 && sess[@"auth"].length == 0)) {
        runWebArtistFallback();
        return;
    }

    [self performVKAPIMethod:@"catalog.getAudioArtist"
                      params:@{@"artist_id": artistIdOrSlug, @"need_blocks": @"1"}
                  completion:^(id responseObj, NSString *usedUA) {
        typeof(self) s = weakSelf;
        if (!s || s.navGeneration != gen) return;
        if (![responseObj isKindOfClass:[NSDictionary class]]) {
            if (artist.name.length > 0) {
                [s performVKAPIMethod:@"audio.search"
                               params:@{@"q": artist.name, @"performer_only": @"1", @"count": @"60", @"sort": @"2"}
                           completion:^(id srObj, NSString *srUA) {
                    typeof(self) s2 = weakSelf;
                    if (!s2 || s2.navGeneration != gen) return;
                    if (![srObj isKindOfClass:[NSDictionary class]]) {
                        runWebArtistFallback();
                        return;
                    }
                    s2.isLoadingArtist = NO;
                    [s2.refreshControl endRefreshing];
                    VKSTOpenArtist *loaded = [[VKSTOpenArtist alloc] init];
                    loaded.name = artist.name ?: @"Исполнитель";
                    loaded.href = artist.href;
                    loaded.photoURL = artist.photoURL;
                    loaded.albums = @[];
                    NSMutableArray<VKSTMusicTrack *> *tr = [NSMutableArray array];
                    for (id a in ([srObj[@"items"] isKindOfClass:[NSArray class]] ? srObj[@"items"] : @[])) {
                        VKSTMusicTrack *t = [s2 trackFromVKAPIDict:a fallbackCover:nil usedUA:srUA];
                        if (t) [tr addObject:t];
                    }
                    loaded.tracks = tr;
                    s2.openArtist = loaded;
                    [s2 rebuildContent];
                }];
            } else {
                runWebArtistFallback();
            }
            return;
        }

        NSDictionary *dict = (NSDictionary *)responseObj;
        VKSTOpenArtist *loaded = [[VKSTOpenArtist alloc] init];
        loaded.href = artist.href;
        loaded.name = artist.name.length > 0 ? artist.name : @"Исполнитель";
        loaded.photoURL = artist.photoURL;
        NSArray *arts = [dict[@"artists"] isKindOfClass:[NSArray class]] ? dict[@"artists"] : nil;
        for (id a in arts) {
            if (![a isKindOfClass:[NSDictionary class]]) continue;
            NSString *n = VKSTMStringVal(a[@"name"]);
            NSURL *p = [s bestPhotoURLFromObject:a[@"photo"]];
            if (loaded.name.length == 0 && n.length > 0) loaded.name = n;
            if (!loaded.photoURL && p) loaded.photoURL = p;
            break;
        }
        NSMutableArray<VKSTMusicPlaylist *> *albums = [NSMutableArray array];
        NSMutableSet<NSString *> *seenAlb = [NSMutableSet set];
        for (id p in ([dict[@"playlists"] isKindOfClass:[NSArray class]] ? dict[@"playlists"] : @[])) {
            VKSTMusicPlaylist *pl = [s playlistFromVKAPIDict:p];
            if (pl && ![seenAlb containsObject:pl.href]) {
                [seenAlb addObject:pl.href];
                [albums addObject:pl];
            }
        }
        NSMutableArray<VKSTMusicTrack *> *tracks = [NSMutableArray array];
        NSMutableSet<NSString *> *seenTr = [NSMutableSet set];
        for (id a in ([dict[@"audios"] isKindOfClass:[NSArray class]] ? dict[@"audios"] : @[])) {
            VKSTMusicTrack *t = [s trackFromVKAPIDict:a fallbackCover:nil usedUA:usedUA];
            if (t && ![seenTr containsObject:t.baseId]) {
                [seenTr addObject:t.baseId];
                [tracks addObject:t];
            }
        }
        if (!loaded.photoURL && albums.firstObject.coverURL) loaded.photoURL = albums.firstObject.coverURL;
        loaded.albums = albums;
        loaded.tracks = tracks;
        s.isLoadingArtist = NO;
        [s.refreshControl endRefreshing];
        s.openArtist = loaded;
        [s rebuildContent];
    }];
}

- (void)openAlbumPlaylist:(VKSTMusicPlaylist *)playlist {
    self.navGeneration += 1;
    NSUInteger gen = self.navGeneration;
    self.isLoadingAlbum = YES;
    VKSTOpenAlbum *stub = [[VKSTOpenAlbum alloc] init];
    stub.title = playlist.title;
    stub.artist = playlist.subtitle;
    stub.coverURL = playlist.coverURL;
    stub.href = playlist.href;
    stub.followHash = @"";
    stub.tracks = @[];
    self.openAlbum = stub;
    [self rebuildContent];

    __weak typeof(self) weakSelf = self;
    void (^runWebAlbumFallback)(void) = ^{
        typeof(self) s = weakSelf;
        if (!s || s.navGeneration != gen) return;
        [s ensureHiddenWebViewIfNeeded];
        [s.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmFetchAlbum === 'function') ? await window.__vkmFetchAlbum(href) : null;"
                                   arguments:@{@"href": playlist.href ?: @""}
                                     inFrame:nil
                              inContentWorld:[WKContentWorld pageWorld]
                           completionHandler:^(id result, NSError *error) {
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.navGeneration != gen) return;
            strongSelf.isLoadingAlbum = NO;
            [strongSelf.refreshControl endRefreshing];
            if ([result isKindOfClass:[NSDictionary class]]) {
                NSDictionary *dict = (NSDictionary *)result;
                VKSTOpenAlbum *loaded = [[VKSTOpenAlbum alloc] init];
                NSString *t = [dict[@"title"] isKindOfClass:[NSString class]] ? dict[@"title"] : @"";
                loaded.title = t.length > 0 ? t : playlist.title;
                loaded.artist = [dict[@"artist"] isKindOfClass:[NSString class]] ? dict[@"artist"] : playlist.subtitle;
                NSString *cov = [dict[@"coverURL"] isKindOfClass:[NSString class]] ? dict[@"coverURL"] : @"";
                loaded.coverURL = (cov.length > 0 ? [NSURL URLWithString:cov] : nil) ?: playlist.coverURL;
                loaded.href = playlist.href;
                loaded.followHash = [dict[@"followHash"] isKindOfClass:[NSString class]] ? dict[@"followHash"] : @"";
                loaded.tracks = [strongSelf parseTracks:dict[@"tracks"]];
                strongSelf.openAlbum = loaded;
            }
            [strongSelf rebuildContent];
        }];
    };

    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:@"(-?\\d+)_(\\d+)(?:_([a-zA-Z0-9]+))?" options:0 error:nil];
    NSTextCheckingResult *m = [rx firstMatchInString:(playlist.href ?: @"") options:0 range:NSMakeRange(0, playlist.href.length)];
    NSDictionary<NSString *, NSString *> *sess = VKSTCopyVKAPISessionParams();
    if (!m || m.numberOfRanges < 3 || (sess[@"token"].length == 0 && sess[@"auth"].length == 0)) {
        runWebAlbumFallback();
        return;
    }

    NSString *ownerId = [playlist.href substringWithRange:[m rangeAtIndex:1]];
    NSString *plId = [playlist.href substringWithRange:[m rangeAtIndex:2]];
    NSString *accessKey = (m.numberOfRanges >= 4 && [m rangeAtIndex:3].location != NSNotFound)
        ? [playlist.href substringWithRange:[m rangeAtIndex:3]]
        : nil;

    NSMutableDictionary *plParams = [@{@"owner_id": ownerId, @"playlist_id": plId, @"extra_fields": @"owner,duration"} mutableCopy];
    NSMutableDictionary *audParams = [@{@"owner_id": ownerId, @"album_id": plId, @"count": @"150"} mutableCopy];
    if (accessKey.length > 0) {
        plParams[@"access_key"] = accessKey;
        audParams[@"access_key"] = accessKey;
    }

    dispatch_group_t grp = dispatch_group_create();
    __block id plResp = nil;
    __block id audResp = nil;
    __block NSString *apiUA = nil;

    dispatch_group_enter(grp);
    [self performVKAPIMethod:@"audio.getPlaylistById" params:plParams completion:^(id responseObj, NSString *usedUA) {
        plResp = responseObj;
        if (usedUA.length > 0) apiUA = usedUA;
        dispatch_group_leave(grp);
    }];

    dispatch_group_enter(grp);
    [self performVKAPIMethod:@"audio.get" params:audParams completion:^(id responseObj, NSString *usedUA) {
        audResp = responseObj;
        if (usedUA.length > 0) apiUA = usedUA;
        dispatch_group_leave(grp);
    }];

    dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
        typeof(self) s = weakSelf;
        if (!s || s.navGeneration != gen) return;
        if (plResp == nil && audResp == nil) {
            runWebAlbumFallback();
            return;
        }
        NSDictionary *plDict = [plResp isKindOfClass:[NSDictionary class]] ? (NSDictionary *)plResp : nil;
        NSURL *albumCover = [s bestPhotoURLFromObject:(plDict[@"photo"] ?: ([plDict[@"thumbs"] isKindOfClass:[NSArray class]] ? [plDict[@"thumbs"] firstObject] : nil))] ?: playlist.coverURL;
        NSArray *rawTracks = ([audResp isKindOfClass:[NSDictionary class]] && [audResp[@"items"] isKindOfClass:[NSArray class]])
            ? audResp[@"items"]
            : ([plDict[@"audios"] isKindOfClass:[NSArray class]] ? plDict[@"audios"] : @[]);
        NSMutableArray<VKSTMusicTrack *> *tracks = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (id item in rawTracks) {
            VKSTMusicTrack *t = [s trackFromVKAPIDict:item fallbackCover:albumCover usedUA:apiUA];
            if (t && ![seen containsObject:t.baseId]) {
                [seen addObject:t.baseId];
                [tracks addObject:t];
            }
        }
        if (tracks.count == 0) {
            runWebAlbumFallback();
            return;
        }
        VKSTOpenAlbum *loaded = [[VKSTOpenAlbum alloc] init];
        NSString *tTitle = [VKSTMStringVal(plDict[@"title"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        loaded.title = tTitle.length > 0 ? tTitle : playlist.title;
        NSString *tArt = [s extractArtistNameFromDict:plDict allowSubtitle:YES];
        loaded.artist = tArt.length > 0 ? tArt : playlist.subtitle;
        loaded.coverURL = albumCover ?: tracks.firstObject.coverURL;
        loaded.href = playlist.href;
        loaded.followHash = @"";
        loaded.tracks = tracks;
        s.isLoadingAlbum = NO;
        [s.refreshControl endRefreshing];
        s.openAlbum = loaded;
        [s rebuildContent];
    });
}

- (void)downloadTrack:(VKSTMusicTrack *)track {
    if (!track || track.baseId.length == 0) return;
    NSString *albumTitle = self.openAlbum.title;
    NSString *coverStr = (track.coverURL ?: self.openAlbum.coverURL).absoluteString;
    NSString *cleanArtist = [(track.artist ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *cleanTitle = [(track.title ?: @"Трек") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *expectedDisplay = (cleanArtist.length > 0 && cleanTitle.length > 0)
        ? [NSString stringWithFormat:@"%@ — %@", cleanArtist, cleanTitle]
        : (cleanTitle.length > 0 ? cleanTitle : (cleanArtist.length > 0 ? cleanArtist : @"Аудиозапись VK"));
    __weak typeof(self) weakSelf = self;
    NSString *reqId = track.fullId.length > 0 ? track.fullId : track.baseId;
    [self resolveStreamURLsForTrackIds:@[reqId] preferCached:YES completion:^(NSDictionary<NSString *, NSString *> *map, NSString *userAgent) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *urlStr = map[reqId] ?: map[track.baseId];
        NSURL *parsedURL = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
        if (!parsedURL || ![parsedURL.scheme.lowercaseString isEqualToString:@"https"]) {
            [strongSelf showStatusToast:@"Не удалось получить ссылку на трек. Попробуйте войти в VK Web."];
            return;
        }
        strongSelf.trackDownloadNameById[track.baseId] = expectedDisplay;
        [strongSelf.downloadingTrackIds addObject:track.baseId];
        [strongSelf rebuildContent];
        [VKSTMusicDownloader downloadTrackWithTitle:(track.title ?: @"Трек")
                                             artist:(track.artist ?: @"")
                                              album:albumTitle
                                           coverURL:coverStr
                                          streamURL:urlStr
                                          userAgent:(userAgent ?: kDesktopUA)];
    }];
}

- (void)downloadCurrentAlbum {
    VKSTOpenAlbum *alb = self.openAlbum;
    if (!alb || alb.tracks.count == 0) return;
    NSString *albumKey = alb.href.length > 0 ? alb.href : (alb.title ?: @"album");
    if ([VKSTMusicDownloader isDownloadingAlbumKey:albumKey]) return;
    NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:alb.tracks.count];
    NSMutableArray<NSDictionary<NSString *, id> *> *trackDicts = [NSMutableArray arrayWithCapacity:alb.tracks.count];
    for (VKSTMusicTrack *t in alb.tracks) {
        NSString *fid = t.fullId.length > 0 ? t.fullId : t.baseId;
        if (fid.length == 0) continue;
        [ids addObject:fid];
        NSMutableDictionary *d = [@{
            @"fullId": fid,
            @"title": t.title ?: @"Трек",
            @"artist": t.artist ?: (alb.artist ?: @"")
        } mutableCopy];
        if (t.coverURL.absoluteString.length > 0) d[@"coverURL"] = t.coverURL.absoluteString;
        [trackDicts addObject:d];
    }
    if (ids.count == 0) return;
    [self.downloadedAlbumHrefs addObject:albumKey];
    [self rebuildContent];
    __weak typeof(self) weakSelf = self;
    [self resolveStreamURLsForTrackIds:ids preferCached:YES completion:^(NSDictionary<NSString *, NSString *> *resolved, NSString *userAgent) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.downloadedAlbumHrefs removeObject:albumKey];
        if (resolved.count == 0) {
            [strongSelf rebuildContent];
            [strongSelf showStatusToast:@"Не удалось получить ссылки на треки альбома."];
            return;
        }
        [VKSTMusicDownloader downloadAlbumWithKey:albumKey
                                            title:(alb.title ?: @"Альбом VK")
                                           artist:(alb.artist ?: @"")
                                         coverURL:alb.coverURL.absoluteString
                                           tracks:trackDicts
                                     resolvedURLs:resolved
                                        userAgent:(userAgent ?: kDesktopUA)];
    }];
}

#pragma mark - Native AVPlayer & Lock Screen Controls

- (void)configureRemoteCommandsIfNeeded {
    if (!self.audioInterruptObserver) {
        __weak typeof(self) weakSelf = self;
        self.audioInterruptObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            AVAudioSessionInterruptionType type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
            if (type == AVAudioSessionInterruptionTypeBegan) {
                [weakSelf.nativePlayer pause];
                weakSelf.isTrackPlaying = NO;
                [weakSelf updateMiniPlayerUI];
            } else if (type == AVAudioSessionInterruptionTypeEnded) {
                AVAudioSessionInterruptionOptions opt = [note.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
                if (opt & AVAudioSessionInterruptionOptionShouldResume) {
                    [weakSelf.nativePlayer play];
                    weakSelf.isTrackPlaying = YES;
                    [weakSelf updateMiniPlayerUI];
                }
            }
        }];
    }
    if (!self.audioRouteObserver) {
        __weak typeof(self) weakSelf = self;
        self.audioRouteObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            AVAudioSessionRouteChangeReason reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
            if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
                [weakSelf.nativePlayer pause];
                weakSelf.isTrackPlaying = NO;
                [weakSelf updateMiniPlayerUI];
            }
        }];
    }
    if (self.remoteCommandsConfigured) return;
    self.remoteCommandsConfigured = YES;
    MPRemoteCommandCenter *c = [MPRemoteCommandCenter sharedCommandCenter];
    __weak typeof(self) weakSelf = self;
    self.remotePlayTarget = [c.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        typeof(self) s = weakSelf;
        if (!s || !s.nativePlayer) return MPRemoteCommandHandlerStatusNoActionableNowPlayingItem;
        [s.nativePlayer play];
        s.isTrackPlaying = YES;
        [s updateMiniPlayerUI];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    self.remotePauseTarget = [c.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        typeof(self) s = weakSelf;
        if (!s || !s.nativePlayer) return MPRemoteCommandHandlerStatusNoActionableNowPlayingItem;
        [s.nativePlayer pause];
        s.isTrackPlaying = NO;
        [s updateMiniPlayerUI];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    self.remoteToggleTarget = [c.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        typeof(self) s = weakSelf;
        if (!s || !s.nativePlayer) return MPRemoteCommandHandlerStatusNoActionableNowPlayingItem;
        [s miniToggleTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    self.remoteNextTarget = [c.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        typeof(self) s = weakSelf;
        if (!s || s.activeQueue.count <= 1) return MPRemoteCommandHandlerStatusNoSuchContent;
        [s miniNextTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    self.remotePrevTarget = [c.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        typeof(self) s = weakSelf;
        if (!s || s.activeQueue.count <= 1) return MPRemoteCommandHandlerStatusNoSuchContent;
        [s miniPrevTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
}

- (void)showStatusToast:(NSString *)message {
    if (message.length == 0 || !self.isViewLoaded) return;
    if (self.statusToastLabel) {
        [self.statusToastLabel removeFromSuperview];
        self.statusToastLabel = nil;
    }
    UILabel *toast = [[UILabel alloc] init];
    toast.text = message;
    toast.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    toast.textColor = [UIColor whiteColor];
    toast.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.84];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.numberOfLines = 2;
    toast.layer.cornerRadius = 14;
    toast.layer.masksToBounds = YES;
    toast.alpha = 0.0;
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:toast];
    CGFloat bottomOffset = self.miniPlayerView.hidden ? -16.0 : -76.0;
    [NSLayoutConstraint activateConstraints:@[
        [toast.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:20],
        [toast.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-20],
        [toast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [toast.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:bottomOffset],
        [toast.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [toast.widthAnchor constraintGreaterThanOrEqualToConstant:180]
    ]];
    self.statusToastLabel = toast;
    [UIView animateWithDuration:0.2 animations:^{
        toast.alpha = 1.0;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UILabel *weakToast = toast;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UILabel *t = weakToast;
        if (!t) return;
        [UIView animateWithDuration:0.25 animations:^{
            t.alpha = 0.0;
        } completion:^(BOOL finished) {
            [t removeFromSuperview];
            if (weakSelf.statusToastLabel == t) weakSelf.statusToastLabel = nil;
        }];
    });
}

- (void)attachTimeObserverToPlayer:(AVPlayer *)player {
    if (!player) return;
    self.miniProgressView.progress = 0.0f;
    __weak typeof(self) weakSelf = self;
    self.playerTimeObserver = [player addPeriodicTimeObserverForInterval:CMTimeMake(1, 2) queue:dispatch_get_main_queue() usingBlock:^(CMTime time) {
        typeof(self) s = weakSelf;
        if (!s || !s.nativePlayer.currentItem) return;
        double cur = CMTimeGetSeconds(time);
        double dur = CMTimeGetSeconds(s.nativePlayer.currentItem.duration);
        if (isfinite(cur) && isfinite(dur) && dur > 0.0) {
            s.miniProgressView.progress = (float)MAX(0.0, MIN(1.0, cur / dur));
            NSMutableDictionary *info = [[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo mutableCopy];
            if (info) {
                info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(cur);
                info[MPMediaItemPropertyPlaybackDuration] = @(dur);
                [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
            }
        }
    }];
}

- (void)loadNowPlayingArtworkFromURL:(nullable NSURL *)url forRequestGen:(NSUInteger)reqGen {
    if (!url || ![url.scheme.lowercaseString isEqualToString:@"https"]) return;
    void (^applyArtwork)(UIImage *) = ^(UIImage *img) {
        if (!img || self.playRequestGen != reqGen) return;
        NSMutableDictionary *info = [[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo mutableCopy];
        if (!info) return;
        MPMediaItemArtwork *art = [[MPMediaItemArtwork alloc] initWithBoundsSize:img.size requestHandler:^UIImage * _Nonnull(CGSize size) {
            return img;
        }];
        info[MPMediaItemPropertyArtwork] = art;
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
    };
    UIImage *cached = [VKSTImageCache() objectForKey:url];
    if (cached) {
        applyArtwork(cached);
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[VKSTImageSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data || err) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) s = weakSelf;
            if (!s || s.playRequestGen != reqGen) return;
            NSMutableDictionary *info = [[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo mutableCopy];
            if (!info) return;
            MPMediaItemArtwork *art = [[MPMediaItemArtwork alloc] initWithBoundsSize:img.size requestHandler:^UIImage * _Nonnull(CGSize size) {
                return img;
            }];
            info[MPMediaItemPropertyArtwork] = art;
            [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
        });
    }] resume];
}

- (void)playLocalFileURL:(NSURL *)fileURL albumName:(NSString *)albumName {
    if (!fileURL) return;
    self.playRequestGen += 1;
    [self configureRemoteCommandsIfNeeded];
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    if (self.playerTimeObserver && self.nativePlayer) {
        [self.nativePlayer removeTimeObserver:self.playerTimeObserver];
        self.playerTimeObserver = nil;
    }
    if (self.playerEndObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:self.playerEndObserver];
        self.playerEndObserver = nil;
    }
    [self.nativePlayer pause];
    self.activeTrackId = nil;
    self.activeQueue = @[];
    self.currentTrackIndex = NSNotFound;
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:fileURL];
    self.nativePlayer = [AVPlayer playerWithPlayerItem:item];
    [self attachTimeObserverToPlayer:self.nativePlayer];
    [self.nativePlayer play];
    self.isTrackPlaying = YES;
    self.miniPlayerView.hidden = NO;
    NSString *title = fileURL.lastPathComponent.stringByDeletingPathExtension ?: @"Аудио";
    NSString *artist = albumName ?: @"Локальный файл";
    self.miniTitleLabel.text = title;
    self.miniArtistLabel.text = artist;
    self.miniCoverView.image = [UIImage systemImageNamed:@"music.note"];
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = @{
        MPMediaItemPropertyTitle: title,
        MPMediaItemPropertyArtist: artist,
        MPNowPlayingInfoPropertyPlaybackRate: @(1.0)
    };
    [self updateMiniPlayerUI];
    __weak typeof(self) weakSelf = self;
    self.playerEndObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:item queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        typeof(self) s = weakSelf;
        if (!s) return;
        s.isTrackPlaying = NO;
        [s updateMiniPlayerUI];
    }];
}

- (void)playTrack:(VKSTMusicTrack *)track inQueue:(NSArray<VKSTMusicTrack *> *)queue {
    if (!track || (track.baseId.length == 0 && track.fullId.length == 0)) return;
    self.playRequestGen += 1;
    NSUInteger reqGen = self.playRequestGen;
    self.activeTrackId = track.baseId;
    self.activeQueue = queue.count > 0 ? queue : @[track];
    self.currentTrackIndex = [self.activeQueue indexOfObjectPassingTest:^BOOL(VKSTMusicTrack *obj, NSUInteger idx, BOOL *stop) {
        return [obj.baseId isEqualToString:track.baseId];
    }];
    [self configureRemoteCommandsIfNeeded];
    [self rebuildContent];

    __weak typeof(self) weakSelf = self;
    NSString *reqId = track.fullId.length > 0 ? track.fullId : track.baseId;
    [self resolveStreamURLsForTrackIds:@[reqId] preferCached:YES completion:^(NSDictionary<NSString *, NSString *> *map, NSString *userAgent) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.playRequestGen != reqGen) return;
        if (![strongSelf.activeTrackId isEqualToString:track.baseId]) return;
        NSString *urlStr = map[reqId] ?: map[track.baseId];
        NSURL *streamURL = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
        if (!streamURL || ![streamURL.scheme.lowercaseString isEqualToString:@"https"]) {
            [strongSelf showStatusToast:@"Не удалось воспроизвести трек. Попробуйте войти в VK Web."];
            return;
        }

        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
        [[AVAudioSession sharedInstance] setActive:YES error:nil];

        if (strongSelf.playerTimeObserver && strongSelf.nativePlayer) {
            [strongSelf.nativePlayer removeTimeObserver:strongSelf.playerTimeObserver];
            strongSelf.playerTimeObserver = nil;
        }
        if (strongSelf.playerEndObserver) {
            [[NSNotificationCenter defaultCenter] removeObserver:strongSelf.playerEndObserver];
            strongSelf.playerEndObserver = nil;
        }
        [strongSelf.nativePlayer pause];
        NSDictionary *assetOpts = (userAgent.length > 0)
            ? @{@"AVURLAssetHTTPHeaderFieldsKey": @{@"User-Agent": userAgent}}
            : nil;
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:streamURL options:assetOpts];
        AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
        strongSelf.nativePlayer = [AVPlayer playerWithPlayerItem:item];
        [strongSelf attachTimeObserverToPlayer:strongSelf.nativePlayer];
        [strongSelf.nativePlayer play];
        strongSelf.isTrackPlaying = YES;

        strongSelf.miniPlayerView.hidden = NO;
        strongSelf.miniTitleLabel.text = track.title;
        strongSelf.miniArtistLabel.text = track.artist;
        NSURL *coverURL = track.coverURL ?: strongSelf.openAlbum.coverURL;
        VKSTLoadImageIntoView(strongSelf.miniCoverView, coverURL);
        [strongSelf updateMiniPlayerUI];
        [strongSelf rebuildContent];

        NSMutableDictionary *info = [@{
            MPMediaItemPropertyTitle: track.title ?: @"",
            MPMediaItemPropertyArtist: track.artist ?: @"",
            MPNowPlayingInfoPropertyPlaybackRate: @(1.0)
        } mutableCopy];
        if (strongSelf.openAlbum.title.length > 0) info[MPMediaItemPropertyAlbumTitle] = strongSelf.openAlbum.title;
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
        [strongSelf loadNowPlayingArtworkFromURL:coverURL forRequestGen:reqGen];

        strongSelf.playerEndObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:item queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            typeof(self) s = weakSelf;
            if (!s) return;
            if (s.activeQueue.count <= 1) {
                s.isTrackPlaying = NO;
                [s updateMiniPlayerUI];
                [s rebuildContent];
            } else {
                [s miniNextTapped];
            }
        }];
    }];
}

- (void)updateMiniPlayerUI {
    NSString *sym = self.isTrackPlaying ? @"pause.fill" : @"play.fill";
    [self.miniPlayPauseBtn setImage:[UIImage systemImageNamed:sym] forState:UIControlStateNormal];
    NSMutableDictionary *info = [[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo mutableCopy];
    if (info) {
        info[MPNowPlayingInfoPropertyPlaybackRate] = @(self.isTrackPlaying ? 1.0 : 0.0);
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
    }
}

- (void)miniToggleTapped {
    if (!self.nativePlayer) return;
    if (self.nativePlayer.rate > 0) {
        [self.nativePlayer pause];
        self.isTrackPlaying = NO;
    } else {
        [self.nativePlayer play];
        self.isTrackPlaying = YES;
    }
    [self updateMiniPlayerUI];
    [self rebuildContent];
}

- (void)miniCloseTapped {
    self.playRequestGen += 1;
    if (self.playerTimeObserver && self.nativePlayer) {
        [self.nativePlayer removeTimeObserver:self.playerTimeObserver];
        self.playerTimeObserver = nil;
    }
    if (self.playerEndObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:self.playerEndObserver];
        self.playerEndObserver = nil;
    }
    [self.nativePlayer pause];
    self.nativePlayer = nil;
    self.isTrackPlaying = NO;
    self.activeTrackId = nil;
    self.activeQueue = @[];
    self.currentTrackIndex = NSNotFound;
    self.miniProgressView.progress = 0.0f;
    self.miniPlayerView.hidden = YES;
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
    [self rebuildContent];
}

- (void)miniNextTapped {
    if (self.activeQueue.count == 0) return;
    NSInteger next = (self.currentTrackIndex == NSNotFound) ? 0 : ((self.currentTrackIndex + 1) % (NSInteger)self.activeQueue.count);
    [self playTrack:self.activeQueue[(NSUInteger)next] inQueue:self.activeQueue];
}

- (void)miniPrevTapped {
    if (self.activeQueue.count == 0) return;
    NSInteger prev = (self.currentTrackIndex == NSNotFound) ? 0 : ((self.currentTrackIndex - 1 + (NSInteger)self.activeQueue.count) % (NSInteger)self.activeQueue.count);
    [self playTrack:self.activeQueue[(NSUInteger)prev] inQueue:self.activeQueue];
}

#pragma mark - Content Builder

- (void)rebuildContent {
    self.backButton.hidden = (self.openAlbum == nil && self.openArtist == nil);
    for (UIView *v in [self.contentStack.arrangedSubviews copy]) {
        [self.contentStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSInteger seg = self.filterControl.selectedSegmentIndex;
    NSArray<VKSTMusicArtist *> *artists = (self.openAlbum == nil && self.openArtist == nil && (seg == 0 || seg == 1)) ? self.searchArtists : @[];
    NSArray<VKSTMusicPlaylist *> *playlists = self.openAlbum != nil ? @[] : (self.openArtist != nil ? self.openArtist.albums : ((seg == 0 || seg == 2) ? self.searchPlaylists : @[]));
    NSArray<VKSTMusicTrack *> *tracks = self.openAlbum != nil ? self.openAlbum.tracks : (self.openArtist != nil ? self.openArtist.tracks : ((seg == 0 || seg == 3) ? self.searchTracks : @[]));

    if (self.openAlbum) {
        [self.contentStack addArrangedSubview:[self buildAlbumHeroCard:self.openAlbum]];
    } else if (self.openArtist) {
        [self.contentStack addArrangedSubview:[self buildArtistHeroCard:self.openArtist]];
    } else {
        UIView *wrap = [self paddedContainer:self.filterControl horizontal:16];
        [self.contentStack addArrangedSubview:wrap];
    }

    if (artists.count > 0) [self.contentStack addArrangedSubview:[self buildArtistsCarousel:artists]];
    if (playlists.count > 0) [self.contentStack addArrangedSubview:[self buildPlaylistsCarousel:playlists]];

    BOOL loading = (self.openAlbum && self.isLoadingAlbum && tracks.count == 0) ||
                   (self.openArtist && self.isLoadingArtist && playlists.count == 0 && tracks.count == 0) ||
                   (self.isSearching && tracks.count == 0 && playlists.count == 0 && artists.count == 0);

    if (loading) {
        NSString *msg = self.openAlbum ? @"Загрузка альбома…" : (self.openArtist ? @"Загрузка дискографии…" : @"Поиск в VK Музыке…");
        [self.contentStack addArrangedSubview:[self buildLoadingView:msg]];
    } else if (!self.openAlbum && !self.openArtist && !self.hasSearchedOnce) {
        if (self.searchHistory.count > 0) {
            [self.contentStack addArrangedSubview:[self buildSearchHistorySection]];
        } else {
            [self.contentStack addArrangedSubview:[self buildEmptyState:@"magnifyingglass"
                                                                  title:@"Поиск по артистам, альбомам и трекам"
                                                               subtitle:@"Введите имя исполнителя, название альбома или трека в строке поиска выше."
                                                              showLogin:NO]];
        }
    } else if (tracks.count == 0 && playlists.count == 0 && artists.count == 0) {
        BOOL hasAnyInOtherFilter = (!self.openAlbum && !self.openArtist && seg != 0 &&
            (self.searchTracks.count > 0 || self.searchPlaylists.count > 0 || self.searchArtists.count > 0));
        if (hasAnyInOtherFilter) {
            [self.contentStack addArrangedSubview:[self buildEmptyState:@"line.3.horizontal.decrease.circle"
                                                                  title:@"В этой категории пусто"
                                                               subtitle:@"Переключите фильтр выше на «Всё», чтобы увидеть остальные результаты."
                                                              showLogin:NO]];
        } else {
            [self.contentStack addArrangedSubview:[self buildEmptyState:@"music.note"
                                                                  title:@"Ничего не найдено"
                                                               subtitle:@"Если вход в VK Web ещё не выполнен, нажмите «Войти в VK (Web)» ниже или иконку ключа вверху."
                                                              showLogin:YES]];
        }
    } else if (tracks.count > 0) {
        [self.contentStack addArrangedSubview:[self buildTracksSection:tracks]];
    }
}

- (UIView *)paddedContainer:(UIView *)child horizontal:(CGFloat)pad {
    UIView *wrap = [[UIView alloc] init];
    child.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:child];
    [NSLayoutConstraint activateConstraints:@[
        [child.topAnchor constraintEqualToAnchor:wrap.topAnchor],
        [child.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor],
        [child.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:pad],
        [child.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-pad]
    ]];
    return wrap;
}

- (UIView *)buildLoadingView:(NSString *)text {
    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spin startAnimating];
    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = text;
    lbl.font = [UIFont systemFontOfSize:13];
    lbl.textColor = [UIColor secondaryLabelColor];
    UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:@[spin, lbl]];
    st.axis = UILayoutConstraintAxisVertical;
    st.alignment = UIStackViewAlignmentCenter;
    st.spacing = 10;
    st.layoutMargins = UIEdgeInsetsMake(44, 16, 44, 16);
    st.layoutMarginsRelativeArrangement = YES;
    return st;
}

- (UIView *)buildEmptyState:(NSString *)symbol title:(NSString *)title subtitle:(NSString *)subtitle showLogin:(BOOL)showLogin {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightRegular];
    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:cfg]];
    iv.tintColor = [UIColor secondaryLabelColor];

    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    t.textAlignment = NSTextAlignmentCenter;
    t.numberOfLines = 2;

    UILabel *sub = [[UILabel alloc] init];
    sub.text = subtitle;
    sub.font = [UIFont systemFontOfSize:13];
    sub.textColor = [UIColor secondaryLabelColor];
    sub.textAlignment = NSTextAlignmentCenter;
    sub.numberOfLines = 0;

    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:iv, t, sub, nil];
    if (showLogin) {
        UIButtonConfiguration *bcfg = [UIButtonConfiguration filledButtonConfiguration];
        bcfg.title = @"Войти в VK (Web)";
        bcfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        UIButton *btn = [UIButton buttonWithConfiguration:bcfg primaryAction:nil];
        [btn addTarget:self action:@selector(openVKWebLogin) forControlEvents:UIControlEventTouchUpInside];
        [views addObject:btn];
    }

    UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:views];
    st.axis = UILayoutConstraintAxisVertical;
    st.alignment = UIStackViewAlignmentCenter;
    st.spacing = 10;
    st.layoutMargins = UIEdgeInsetsMake(36, 24, 36, 24);
    st.layoutMarginsRelativeArrangement = YES;
    return st;
}

- (UIView *)buildSearchHistorySection {
    UIStackView *outer = [[UIStackView alloc] init];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.spacing = 8;

    UILabel *hdr = [[UILabel alloc] init];
    hdr.text = @"История поиска";
    hdr.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];

    UIButton *clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [clearBtn setTitle:@"Очистить" forState:UIControlStateNormal];
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [clearBtn setTitleColor:[UIColor secondaryLabelColor] forState:UIControlStateNormal];
    [clearBtn addTarget:self action:@selector(clearHistoryTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *hdrRow = [[UIStackView alloc] initWithArrangedSubviews:@[hdr, clearBtn]];
    hdrRow.axis = UILayoutConstraintAxisHorizontal;
    [outer addArrangedSubview:[self paddedContainer:hdrRow horizontal:16]];

    UIStackView *card = [[UIStackView alloc] init];
    card.axis = UILayoutConstraintAxisVertical;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 16;
    card.layer.masksToBounds = YES;

    for (NSUInteger i = 0; i < self.searchHistory.count; i++) {
        NSString *q = self.searchHistory[i];
        UIButton *rowBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        rowBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        UIButtonConfiguration *rcfg = [UIButtonConfiguration plainButtonConfiguration];
        rcfg.image = [UIImage systemImageNamed:@"clock.arrow.circlepath"];
        rcfg.imagePadding = 10;
        rcfg.title = q;
        rcfg.baseForegroundColor = [UIColor labelColor];
        rcfg.contentInsets = NSDirectionalEdgeInsetsMake(10, 14, 10, 14);
        rowBtn.configuration = rcfg;
        rowBtn.tag = (NSInteger)i;
        [rowBtn addTarget:self action:@selector(historyItemTapped:) forControlEvents:UIControlEventTouchUpInside];
        [card addArrangedSubview:rowBtn];
    }
    [outer addArrangedSubview:[self paddedContainer:card horizontal:16]];
    return outer;
}

- (void)clearHistoryTapped {
    [self.searchHistory removeAllObjects];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kSearchHistoryKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kSearchHistoryDateKey];
    [self rebuildContent];
}

- (void)historyItemTapped:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.searchHistory.count) return;
    NSString *q = self.searchHistory[(NSUInteger)sender.tag];
    self.searchField.text = q;
    [self.searchField resignFirstResponder];
    [self searchMusic:q];
}

- (UIView *)buildAlbumHeroCard:(VKSTOpenAlbum *)album {
    NSString *albumKey = album.href.length > 0 ? album.href : (album.title ?: @"album");
    BOOL isPreparing = [self.downloadedAlbumHrefs containsObject:albumKey];
    BOOL isDownloading = [VKSTMusicDownloader isDownloadingAlbumKey:albumKey];
    NSInteger localCount = [VKSTMusicDownloader downloadedCountForAlbumTitle:(album.title ?: @"")];
    BOOL isCompleted = !isDownloading && !isPreparing && ([VKSTMusicDownloader isAlbumCompletedKey:albumKey] || (album.tracks.count > 0 && localCount >= (NSInteger)album.tracks.count));
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 18;

    UIImageView *cov = [[UIImageView alloc] init];
    cov.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.18];
    cov.contentMode = UIViewContentModeScaleAspectFill;
    cov.layer.cornerRadius = 14;
    cov.layer.masksToBounds = YES;
    cov.translatesAutoresizingMaskIntoConstraints = NO;
    VKSTLoadImageIntoView(cov, album.coverURL);

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.text = album.title;
    titleLbl.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    titleLbl.numberOfLines = 2;

    UILabel *artLbl = [[UILabel alloc] init];
    artLbl.text = album.artist;
    artLbl.font = [UIFont systemFontOfSize:14];
    artLbl.textColor = [UIColor secondaryLabelColor];

    UILabel *cntLbl = [[UILabel alloc] init];
    cntLbl.text = [NSString stringWithFormat:@"%lu треков", (unsigned long)album.tracks.count];
    cntLbl.font = [UIFont systemFontOfSize:12];
    cntLbl.textColor = [UIColor secondaryLabelColor];

    UIButtonConfiguration *acfg = [UIButtonConfiguration tintedButtonConfiguration];
    if (isDownloading) {
        NSInteger done = [VKSTMusicDownloader activeAlbumCompletedCount];
        NSInteger total = [VKSTMusicDownloader activeAlbumTotalCount];
        acfg.title = (total > 0) ? [NSString stringWithFormat:@"Скачивается %ld из %ld…", (long)done, (long)total] : @"Скачивается…";
        acfg.image = [UIImage systemImageNamed:@"arrow.down.circle"];
        acfg.baseBackgroundColor = [UIColor systemOrangeColor];
        acfg.baseForegroundColor = [UIColor systemOrangeColor];
    } else if (isPreparing) {
        acfg.title = @"Подготовка…";
        acfg.image = [UIImage systemImageNamed:@"arrow.down.circle"];
        acfg.baseBackgroundColor = [UIColor systemOrangeColor];
        acfg.baseForegroundColor = [UIColor systemOrangeColor];
    } else if (isCompleted) {
        NSInteger shown = MAX(localCount, (NSInteger)album.tracks.count);
        acfg.title = [NSString stringWithFormat:@"Скачано (%ld)", (long)shown];
        acfg.image = [UIImage systemImageNamed:@"checkmark.circle.fill"];
        acfg.baseBackgroundColor = [UIColor systemGreenColor];
        acfg.baseForegroundColor = [UIColor systemGreenColor];
    } else if (localCount > 0 && album.tracks.count > 0) {
        acfg.title = [NSString stringWithFormat:@"Докачать (%ld из %lu)", (long)localCount, (unsigned long)album.tracks.count];
        acfg.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
        acfg.baseBackgroundColor = [UIColor systemBlueColor];
        acfg.baseForegroundColor = [UIColor systemBlueColor];
    } else {
        acfg.title = @"Скачать альбом";
        acfg.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
        acfg.baseBackgroundColor = [UIColor systemBlueColor];
        acfg.baseForegroundColor = [UIColor systemBlueColor];
    }
    acfg.imagePadding = 6;
    acfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *addBtn = [UIButton buttonWithConfiguration:acfg primaryAction:nil];
    [addBtn addTarget:self action:@selector(downloadCurrentAlbum) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *info = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, artLbl, cntLbl, addBtn]];
    info.axis = UILayoutConstraintAxisVertical;
    info.alignment = UIStackViewAlignmentLeading;
    info.spacing = 4;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[cov, info]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 14;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [cov.widthAnchor constraintEqualToConstant:84],
        [cov.heightAnchor constraintEqualToConstant:84],
        [row.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
        [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14]
    ]];
    return [self paddedContainer:card horizontal:16];
}

- (UIView *)buildArtistHeroCard:(VKSTOpenArtist *)artist {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 18;

    UIImageView *cov = [[UIImageView alloc] init];
    cov.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.18];
    cov.contentMode = UIViewContentModeScaleAspectFill;
    cov.layer.cornerRadius = 38;
    cov.layer.masksToBounds = YES;
    cov.translatesAutoresizingMaskIntoConstraints = NO;
    VKSTLoadImageIntoView(cov, artist.photoURL);

    UILabel *nameLbl = [[UILabel alloc] init];
    nameLbl.text = artist.name;
    nameLbl.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    nameLbl.numberOfLines = 2;

    UILabel *subLbl = [[UILabel alloc] init];
    subLbl.text = [NSString stringWithFormat:@"%lu релизов • %lu треков", (unsigned long)artist.albums.count, (unsigned long)artist.tracks.count];
    subLbl.font = [UIFont systemFontOfSize:13];
    subLbl.textColor = [UIColor secondaryLabelColor];

    UIStackView *info = [[UIStackView alloc] initWithArrangedSubviews:@[nameLbl, subLbl]];
    info.axis = UILayoutConstraintAxisVertical;
    info.spacing = 4;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[cov, info]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 14;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [cov.widthAnchor constraintEqualToConstant:76],
        [cov.heightAnchor constraintEqualToConstant:76],
        [row.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
        [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14]
    ]];
    return [self paddedContainer:card horizontal:16];
}

- (UIView *)buildArtistsCarousel:(NSArray<VKSTMusicArtist *> *)artists {
    UIStackView *sec = [[UIStackView alloc] init];
    sec.axis = UILayoutConstraintAxisVertical;
    sec.spacing = 8;

    UILabel *hdr = [[UILabel alloc] init];
    hdr.text = @"Исполнители";
    hdr.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    [sec addArrangedSubview:[self paddedContainer:hdr horizontal:16]];

    UIScrollView *sc = [[UIScrollView alloc] init];
    sc.showsHorizontalScrollIndicator = NO;
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 14;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [sc addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [sc.heightAnchor constraintEqualToConstant:106],
        [row.topAnchor constraintEqualToAnchor:sc.contentLayoutGuide.topAnchor],
        [row.bottomAnchor constraintEqualToAnchor:sc.contentLayoutGuide.bottomAnchor],
        [row.leadingAnchor constraintEqualToAnchor:sc.contentLayoutGuide.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:sc.contentLayoutGuide.trailingAnchor constant:-16],
        [row.heightAnchor constraintEqualToAnchor:sc.frameLayoutGuide.heightAnchor]
    ]];

    for (NSUInteger i = 0; i < artists.count; i++) {
        VKSTMusicArtist *art = artists[i];
        UIControl *item = [[UIControl alloc] init];
        item.tag = (NSInteger)i;
        item.isAccessibilityElement = YES;
        item.accessibilityLabel = art.name;
        item.accessibilityTraits = UIAccessibilityTraitButton;
        [item addTarget:self action:@selector(artistCardTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] init];
        iv.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.18];
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.layer.cornerRadius = 39;
        iv.layer.masksToBounds = YES;
        iv.userInteractionEnabled = NO;
        iv.translatesAutoresizingMaskIntoConstraints = NO;
        VKSTLoadImageIntoView(iv, art.photoURL);

        UILabel *lbl = [[UILabel alloc] init];
        lbl.text = art.name;
        lbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.userInteractionEnabled = NO;
        lbl.translatesAutoresizingMaskIntoConstraints = NO;

        [item addSubview:iv];
        [item addSubview:lbl];
        [NSLayoutConstraint activateConstraints:@[
            [item.widthAnchor constraintEqualToConstant:84],
            [item.heightAnchor constraintEqualToConstant:106],
            [iv.topAnchor constraintEqualToAnchor:item.topAnchor],
            [iv.centerXAnchor constraintEqualToAnchor:item.centerXAnchor],
            [iv.widthAnchor constraintEqualToConstant:78],
            [iv.heightAnchor constraintEqualToConstant:78],
            [lbl.topAnchor constraintEqualToAnchor:iv.bottomAnchor constant:6],
            [lbl.leadingAnchor constraintEqualToAnchor:item.leadingAnchor],
            [lbl.trailingAnchor constraintEqualToAnchor:item.trailingAnchor]
        ]];
        [row addArrangedSubview:item];
    }
    [sec addArrangedSubview:sc];
    return sec;
}

- (void)artistCardTapped:(UIControl *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.searchArtists.count) return;
    [self.searchField resignFirstResponder];
    [self openArtistProfile:self.searchArtists[(NSUInteger)sender.tag]];
}

- (UIView *)buildPlaylistsCarousel:(NSArray<VKSTMusicPlaylist *> *)playlists {
    UIStackView *sec = [[UIStackView alloc] init];
    sec.axis = UILayoutConstraintAxisVertical;
    sec.spacing = 8;

    UILabel *hdr = [[UILabel alloc] init];
    hdr.text = self.openArtist ? [NSString stringWithFormat:@"Дискография (%lu)", (unsigned long)playlists.count] : @"Альбомы и плейлисты";
    hdr.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    [sec addArrangedSubview:[self paddedContainer:hdr horizontal:16]];

    UIScrollView *sc = [[UIScrollView alloc] init];
    sc.showsHorizontalScrollIndicator = NO;
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [sc addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [sc.heightAnchor constraintEqualToConstant:166],
        [row.topAnchor constraintEqualToAnchor:sc.contentLayoutGuide.topAnchor],
        [row.bottomAnchor constraintEqualToAnchor:sc.contentLayoutGuide.bottomAnchor],
        [row.leadingAnchor constraintEqualToAnchor:sc.contentLayoutGuide.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:sc.contentLayoutGuide.trailingAnchor constant:-16],
        [row.heightAnchor constraintEqualToAnchor:sc.frameLayoutGuide.heightAnchor]
    ]];

    for (NSUInteger i = 0; i < playlists.count; i++) {
        VKSTMusicPlaylist *pl = playlists[i];
        UIControl *item = [[UIControl alloc] init];
        item.tag = (NSInteger)i;
        item.isAccessibilityElement = YES;
        item.accessibilityLabel = pl.title;
        item.accessibilityTraits = UIAccessibilityTraitButton;
        [item addTarget:self action:@selector(playlistCardTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] init];
        iv.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.18];
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.layer.cornerRadius = 14;
        iv.layer.masksToBounds = YES;
        iv.userInteractionEnabled = NO;
        iv.translatesAutoresizingMaskIntoConstraints = NO;
        VKSTLoadImageIntoView(iv, pl.coverURL);

        UILabel *t = [[UILabel alloc] init];
        t.text = pl.title;
        t.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        t.userInteractionEnabled = NO;
        t.translatesAutoresizingMaskIntoConstraints = NO;

        UILabel *s = [[UILabel alloc] init];
        s.text = pl.subtitle;
        s.font = [UIFont systemFontOfSize:11];
        s.textColor = [UIColor secondaryLabelColor];
        s.userInteractionEnabled = NO;
        s.translatesAutoresizingMaskIntoConstraints = NO;

        [item addSubview:iv];
        [item addSubview:t];
        [item addSubview:s];
        [NSLayoutConstraint activateConstraints:@[
            [item.widthAnchor constraintEqualToConstant:124],
            [item.heightAnchor constraintEqualToConstant:166],
            [iv.topAnchor constraintEqualToAnchor:item.topAnchor],
            [iv.leadingAnchor constraintEqualToAnchor:item.leadingAnchor],
            [iv.widthAnchor constraintEqualToConstant:124],
            [iv.heightAnchor constraintEqualToConstant:124],
            [t.topAnchor constraintEqualToAnchor:iv.bottomAnchor constant:6],
            [t.leadingAnchor constraintEqualToAnchor:item.leadingAnchor],
            [t.trailingAnchor constraintEqualToAnchor:item.trailingAnchor],
            [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
            [s.leadingAnchor constraintEqualToAnchor:item.leadingAnchor],
            [s.trailingAnchor constraintEqualToAnchor:item.trailingAnchor]
        ]];
        [row addArrangedSubview:item];
    }
    [sec addArrangedSubview:sc];
    return sec;
}

- (void)playlistCardTapped:(UIControl *)sender {
    NSArray<VKSTMusicPlaylist *> *list = self.openArtist ? self.openArtist.albums : self.searchPlaylists;
    if (sender.tag < 0 || sender.tag >= (NSInteger)list.count) return;
    [self.searchField resignFirstResponder];
    [self openAlbumPlaylist:list[(NSUInteger)sender.tag]];
}

- (UIView *)buildTracksSection:(NSArray<VKSTMusicTrack *> *)tracks {
    UIStackView *sec = [[UIStackView alloc] init];
    sec.axis = UILayoutConstraintAxisVertical;
    sec.spacing = 4;

    UILabel *hdr = [[UILabel alloc] init];
    hdr.text = self.openAlbum ? @"Треки альбома" : @"Треки";
    hdr.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    UILabel *cnt = [[UILabel alloc] init];
    cnt.text = [NSString stringWithFormat:@"%lu", (unsigned long)tracks.count];
    cnt.font = [UIFont systemFontOfSize:13];
    cnt.textColor = [UIColor secondaryLabelColor];
    UIStackView *hdrRow = [[UIStackView alloc] initWithArrangedSubviews:@[hdr, cnt]];
    hdrRow.axis = UILayoutConstraintAxisHorizontal;
    [sec addArrangedSubview:[self paddedContainer:hdrRow horizontal:16]];

    for (NSUInteger i = 0; i < tracks.count; i++) {
        VKSTMusicTrack *tr = tracks[i];
        BOOL isCur = [self.activeTrackId isEqualToString:tr.baseId];
        BOOL isDownloaded = [self.downloadedTrackIds containsObject:tr.baseId];
        BOOL isDownloading = [self.downloadingTrackIds containsObject:tr.baseId];

        UIView *rowWrap = [[UIView alloc] init];
        UIControl *tapArea = [[UIControl alloc] init];
        tapArea.tag = (NSInteger)i;
        tapArea.isAccessibilityElement = YES;
        tapArea.accessibilityLabel = tr.artist.length > 0 ? [NSString stringWithFormat:@"%@ — %@", tr.title ?: @"", tr.artist] : (tr.title ?: @"Трек");
        tapArea.accessibilityTraits = UIAccessibilityTraitButton;
        [tapArea addTarget:self action:@selector(trackRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        tapArea.translatesAutoresizingMaskIntoConstraints = NO;

        UIImageView *cov = [[UIImageView alloc] init];
        cov.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.18];
        cov.contentMode = UIViewContentModeScaleAspectFill;
        cov.layer.cornerRadius = 9;
        cov.layer.masksToBounds = YES;
        cov.userInteractionEnabled = NO;
        cov.translatesAutoresizingMaskIntoConstraints = NO;
        VKSTLoadImageIntoView(cov, tr.coverURL ?: self.openAlbum.coverURL);

        if (isCur && self.isTrackPlaying) {
            UIView *ov = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 46, 46)];
            ov.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
            UIImageView *wv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"waveform"]];
            wv.tintColor = [UIColor whiteColor];
            wv.contentMode = UIViewContentModeCenter;
            wv.frame = ov.bounds;
            [ov addSubview:wv];
            [cov addSubview:ov];
        }

        UILabel *tl = [[UILabel alloc] init];
        tl.text = tr.title;
        tl.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        tl.textColor = isCur ? [UIColor systemBlueColor] : [UIColor labelColor];
        tl.userInteractionEnabled = NO;

        UILabel *al = [[UILabel alloc] init];
        al.text = tr.artist;
        al.font = [UIFont systemFontOfSize:12];
        al.textColor = [UIColor secondaryLabelColor];
        al.userInteractionEnabled = NO;

        UIStackView *txt = [[UIStackView alloc] initWithArrangedSubviews:@[tl, al]];
        txt.axis = UILayoutConstraintAxisVertical;
        txt.spacing = 2;
        txt.userInteractionEnabled = NO;
        txt.translatesAutoresizingMaskIntoConstraints = NO;

        UILabel *dl = [[UILabel alloc] init];
        dl.text = tr.duration;
        dl.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
        dl.textColor = [UIColor secondaryLabelColor];
        dl.userInteractionEnabled = NO;
        dl.translatesAutoresizingMaskIntoConstraints = NO;
        [dl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        [tapArea addSubview:cov];
        [tapArea addSubview:txt];
        [tapArea addSubview:dl];

        UIButton *addBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        NSString *dlSym = isDownloaded ? @"checkmark.circle.fill" : @"arrow.down.circle";
        [addBtn setImage:[UIImage systemImageNamed:dlSym] forState:UIControlStateNormal];
        addBtn.tintColor = isDownloaded ? [UIColor systemGreenColor] : (isDownloading ? [UIColor systemOrangeColor] : [UIColor systemBlueColor]);
        addBtn.accessibilityLabel = isDownloaded ? @"Скачано" : (isDownloading ? @"Скачивается" : @"Скачать трек");
        addBtn.tag = (NSInteger)i;
        addBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [addBtn addTarget:self action:@selector(trackDownloadTapped:) forControlEvents:UIControlEventTouchUpInside];

        [rowWrap addSubview:tapArea];
        [rowWrap addSubview:addBtn];

        [NSLayoutConstraint activateConstraints:@[
            [rowWrap.heightAnchor constraintEqualToConstant:58],
            [tapArea.topAnchor constraintEqualToAnchor:rowWrap.topAnchor],
            [tapArea.bottomAnchor constraintEqualToAnchor:rowWrap.bottomAnchor],
            [tapArea.leadingAnchor constraintEqualToAnchor:rowWrap.leadingAnchor constant:16],
            [tapArea.trailingAnchor constraintEqualToAnchor:addBtn.leadingAnchor constant:-6],

            [cov.leadingAnchor constraintEqualToAnchor:tapArea.leadingAnchor],
            [cov.centerYAnchor constraintEqualToAnchor:tapArea.centerYAnchor],
            [cov.widthAnchor constraintEqualToConstant:46],
            [cov.heightAnchor constraintEqualToConstant:46],

            [txt.leadingAnchor constraintEqualToAnchor:cov.trailingAnchor constant:12],
            [txt.centerYAnchor constraintEqualToAnchor:tapArea.centerYAnchor],
            [txt.trailingAnchor constraintEqualToAnchor:dl.leadingAnchor constant:-8],

            [dl.trailingAnchor constraintEqualToAnchor:tapArea.trailingAnchor],
            [dl.centerYAnchor constraintEqualToAnchor:tapArea.centerYAnchor],

            [addBtn.trailingAnchor constraintEqualToAnchor:rowWrap.trailingAnchor constant:-14],
            [addBtn.centerYAnchor constraintEqualToAnchor:rowWrap.centerYAnchor],
            [addBtn.widthAnchor constraintEqualToConstant:32],
            [addBtn.heightAnchor constraintEqualToConstant:32]
        ]];
        [sec addArrangedSubview:rowWrap];
    }
    return sec;
}

- (NSArray<VKSTMusicTrack *> *)currentDisplayedTracks {
    if (self.openAlbum) return self.openAlbum.tracks;
    if (self.openArtist) return self.openArtist.tracks;
    return self.searchTracks;
}

- (void)trackRowTapped:(UIControl *)sender {
    NSArray<VKSTMusicTrack *> *tracks = [self currentDisplayedTracks];
    if (sender.tag < 0 || sender.tag >= (NSInteger)tracks.count) return;
    [self.searchField resignFirstResponder];
    [self playTrack:tracks[(NSUInteger)sender.tag] inQueue:tracks];
}

- (void)trackDownloadTapped:(UIButton *)sender {
    NSArray<VKSTMusicTrack *> *tracks = [self currentDisplayedTracks];
    if (sender.tag < 0 || sender.tag >= (NSInteger)tracks.count) return;
    [self downloadTrack:tracks[(NSUInteger)sender.tag]];
}

@end

static NSString *const kVKSTUnifiedLastSegmentKey = @"vkst_unified_music_last_seg";

@interface VKSTUnifiedMusicTabController ()
@property (nonatomic, strong, readwrite) VKSTMusicMenuViewController *musicMenuController;
@property (nonatomic, strong, nullable, readwrite) UIViewController *originalMusicController;
@property (nonatomic, assign) NSInteger activeSegment;
@property (nonatomic, assign) NSInteger defaultMode;
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIButton *headerBackButton;
@property (nonatomic, strong) UISegmentedControl *modeControl;
@property (nonatomic, strong) UIButton *downloadsButton;
@property (nonatomic, strong) UIView *contentContainerView;
@property (nonatomic, assign) BOOL didAttachMenuChild;
@property (nonatomic, assign) BOOL isAppeared;
@property (nonatomic, weak, nullable) UIViewController *visibleChildController;
@property (nonatomic, weak, nullable) UIViewController *pendingAppearChild;
@end

@implementation VKSTUnifiedMusicTabController

- (instancetype)initWithOriginalMusicController:(UIViewController *)origVC
                                    defaultMode:(NSInteger)defaultMode {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _defaultMode = defaultMode;
        _originalMusicController = origVC;
        _musicMenuController = [[VKSTMusicMenuViewController alloc] init];
        _musicMenuController.embeddedInUnifiedTab = YES;
        _activeSegment = [self resolvedInitialSegmentForMode:defaultMode];
    }
    return self;
}

- (NSInteger)resolvedInitialSegmentForMode:(NSInteger)mode {
    if (mode == 1) return 0;
    if (mode == 2) return 1;
    NSInteger saved = [[NSUserDefaults standardUserDefaults] integerForKey:kVKSTUnifiedLastSegmentKey];
    return (saved == 1) ? 1 : 0;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.headerView = [[UIView alloc] init];
    self.headerView.backgroundColor = [UIColor systemBackgroundColor];
    self.headerView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.headerView];

    UIStackView *controlsRow = [[UIStackView alloc] init];
    controlsRow.axis = UILayoutConstraintAxisHorizontal;
    controlsRow.alignment = UIStackViewAlignmentCenter;
    controlsRow.spacing = 10;
    controlsRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.headerView addSubview:controlsRow];

    self.headerBackButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *backCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    [self.headerBackButton setImage:[UIImage systemImageNamed:@"chevron.left" withConfiguration:backCfg] forState:UIControlStateNormal];
    self.headerBackButton.tintColor = [UIColor labelColor];
    self.headerBackButton.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.headerBackButton.layer.cornerRadius = 16;
    self.headerBackButton.accessibilityLabel = @"Назад";
    self.headerBackButton.hidden = YES;
    self.headerBackButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.headerBackButton addTarget:self action:@selector(headerBackTapped) forControlEvents:UIControlEventTouchUpInside];
    [controlsRow addArrangedSubview:self.headerBackButton];

    self.modeControl = [[UISegmentedControl alloc] initWithItems:@[@"VK Музыка", @"Загрузчик"]];
    self.modeControl.selectedSegmentIndex = self.activeSegment;
    self.modeControl.translatesAutoresizingMaskIntoConstraints = NO;
    [self.modeControl setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self.modeControl addTarget:self action:@selector(modeSegmentChanged:) forControlEvents:UIControlEventValueChanged];
    [controlsRow addArrangedSubview:self.modeControl];

    self.downloadsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    [self.downloadsButton setImage:[UIImage systemImageNamed:@"arrow.down.circle.fill" withConfiguration:cfg] forState:UIControlStateNormal];
    self.downloadsButton.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.downloadsButton.layer.cornerRadius = 16;
    self.downloadsButton.accessibilityLabel = @"Загрузки";
    self.downloadsButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.downloadsButton addTarget:self action:@selector(openDownloadsTapped) forControlEvents:UIControlEventTouchUpInside];
    [controlsRow addArrangedSubview:self.downloadsButton];

    UIView *sep = [[UIView alloc] init];
    sep.backgroundColor = [UIColor separatorColor];
    sep.translatesAutoresizingMaskIntoConstraints = NO;
    [self.headerView addSubview:sep];

    self.contentContainerView = [[UIView alloc] init];
    self.contentContainerView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.contentContainerView];

    [NSLayoutConstraint activateConstraints:@[
        [self.headerView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.headerView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.headerView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],

        [controlsRow.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:2],
        [controlsRow.leadingAnchor constraintEqualToAnchor:self.headerView.leadingAnchor constant:14],
        [controlsRow.trailingAnchor constraintEqualToAnchor:self.headerView.trailingAnchor constant:-14],
        [controlsRow.heightAnchor constraintEqualToConstant:38],
        [controlsRow.bottomAnchor constraintEqualToAnchor:sep.topAnchor constant:-5],

        [self.headerBackButton.widthAnchor constraintEqualToConstant:32],
        [self.headerBackButton.heightAnchor constraintEqualToConstant:32],
        [self.modeControl.heightAnchor constraintEqualToConstant:32],
        [self.downloadsButton.widthAnchor constraintEqualToConstant:32],
        [self.downloadsButton.heightAnchor constraintEqualToConstant:32],

        [sep.leadingAnchor constraintEqualToAnchor:self.headerView.leadingAnchor],
        [sep.trailingAnchor constraintEqualToAnchor:self.headerView.trailingAnchor],
        [sep.bottomAnchor constraintEqualToAnchor:self.headerView.bottomAnchor],
        [sep.heightAnchor constraintEqualToConstant:0.5],

        [self.contentContainerView.topAnchor constraintEqualToAnchor:self.headerView.bottomAnchor],
        [self.contentContainerView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.contentContainerView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.contentContainerView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onDownloadProgressChanged) name:VKSTMusicDownloadProgressNotification object:nil];
    [self updateDownloadsButtonAppearance];
    [self embedChildControllersIfNeeded];
    [self syncVisibleSegment];
}

- (BOOL)shouldAutomaticallyForwardAppearanceMethods {
    return NO;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self syncVisibleSegment];
    BOOL showOrig = (self.activeSegment == 0) && (self.originalMusicController != nil);
    UIViewController *target = showOrig ? self.originalMusicController : self.musicMenuController;
    if (target && target.parentViewController == self && target != self.visibleChildController) {
        if (self.visibleChildController && self.visibleChildController.parentViewController == self) {
            [self.visibleChildController beginAppearanceTransition:NO animated:NO];
            [self.visibleChildController endAppearanceTransition];
        }
        [target beginAppearanceTransition:YES animated:animated];
        self.pendingAppearChild = target;
    } else if (target && target.parentViewController == self && !self.isAppeared) {
        [target beginAppearanceTransition:YES animated:animated];
        self.pendingAppearChild = target;
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.isAppeared = YES;
    UIViewController *pending = self.pendingAppearChild;
    self.pendingAppearChild = nil;
    if (pending && pending.parentViewController == self) {
        [pending endAppearanceTransition];
        self.visibleChildController = pending;
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    self.isAppeared = NO;
    self.pendingAppearChild = nil;
    if (self.visibleChildController && self.visibleChildController.parentViewController == self) {
        [self.visibleChildController beginAppearanceTransition:NO animated:animated];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.visibleChildController && self.visibleChildController.parentViewController == self) {
        [self.visibleChildController endAppearanceTransition];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)embedChildControllersIfNeeded {
    if (!self.isViewLoaded) return;
    BOOL needOrigNow = (self.activeSegment == 0) && (self.originalMusicController != nil);
    if (needOrigNow && self.originalMusicController && self.originalMusicController.parentViewController != self) {
        if (self.originalMusicController.parentViewController) {
            [self.originalMusicController willMoveToParentViewController:nil];
            [self.originalMusicController.view removeFromSuperview];
            [self.originalMusicController removeFromParentViewController];
        }
        [self addChildViewController:self.originalMusicController];
        UIView *ov = self.originalMusicController.view;
        ov.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentContainerView addSubview:ov];
        [NSLayoutConstraint activateConstraints:@[
            [ov.topAnchor constraintEqualToAnchor:self.contentContainerView.topAnchor],
            [ov.leadingAnchor constraintEqualToAnchor:self.contentContainerView.leadingAnchor],
            [ov.trailingAnchor constraintEqualToAnchor:self.contentContainerView.trailingAnchor],
            [ov.bottomAnchor constraintEqualToAnchor:self.contentContainerView.bottomAnchor]
        ]];
        [self.originalMusicController didMoveToParentViewController:self];
    }
    BOOL needMenuNow = (self.activeSegment == 1) || (self.originalMusicController == nil);
    if (needMenuNow && !self.didAttachMenuChild && self.musicMenuController) {
        self.didAttachMenuChild = YES;
        [self addChildViewController:self.musicMenuController];
        UIView *mv = self.musicMenuController.view;
        mv.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentContainerView addSubview:mv];
        [NSLayoutConstraint activateConstraints:@[
            [mv.topAnchor constraintEqualToAnchor:self.contentContainerView.topAnchor],
            [mv.leadingAnchor constraintEqualToAnchor:self.contentContainerView.leadingAnchor],
            [mv.trailingAnchor constraintEqualToAnchor:self.contentContainerView.trailingAnchor],
            [mv.bottomAnchor constraintEqualToAnchor:self.contentContainerView.bottomAnchor]
        ]];
        [self.musicMenuController didMoveToParentViewController:self];
    }
}

- (void)updateOriginalMusicController:(UIViewController *)origVC {
    if (self.originalMusicController == origVC) return;
    if (self.originalMusicController) {
        if (self.isAppeared && self.visibleChildController == self.originalMusicController) {
            [self.originalMusicController beginAppearanceTransition:NO animated:NO];
            [self.originalMusicController endAppearanceTransition];
            self.visibleChildController = nil;
        }
        [self.originalMusicController willMoveToParentViewController:nil];
        [self.originalMusicController.view removeFromSuperview];
        [self.originalMusicController removeFromParentViewController];
    }
    self.originalMusicController = origVC;
    if (self.isViewLoaded) {
        [self embedChildControllersIfNeeded];
        [self syncVisibleSegment];
    }
}

- (void)detachOriginalMusicController {
    if (!self.originalMusicController) return;
    if (self.isAppeared && self.visibleChildController == self.originalMusicController) {
        [self.originalMusicController beginAppearanceTransition:NO animated:NO];
        [self.originalMusicController endAppearanceTransition];
        self.visibleChildController = nil;
    }
    [self.originalMusicController willMoveToParentViewController:nil];
    [self.originalMusicController.view removeFromSuperview];
    [self.originalMusicController removeFromParentViewController];
    self.originalMusicController = nil;
}

- (void)applyDefaultMode:(NSInteger)defaultMode {
    self.defaultMode = defaultMode;
    NSInteger seg = [self resolvedInitialSegmentForMode:defaultMode];
    if (self.activeSegment != seg) {
        self.activeSegment = seg;
        if (self.isViewLoaded) {
            self.modeControl.selectedSegmentIndex = seg;
            [self syncVisibleSegment];
        }
    }
}

- (void)syncVisibleSegment {
    if (!self.isViewLoaded) return;
    [self embedChildControllersIfNeeded];
    BOOL showOrig = (self.activeSegment == 0) && (self.originalMusicController != nil);
    self.modeControl.selectedSegmentIndex = showOrig ? 0 : 1;
    if (self.originalMusicController && self.originalMusicController.parentViewController == self) {
        self.originalMusicController.view.hidden = !showOrig;
        self.originalMusicController.view.userInteractionEnabled = showOrig;
        if (showOrig) {
            [self.contentContainerView bringSubviewToFront:self.originalMusicController.view];
            [self.originalMusicController.view setNeedsLayout];
        }
    }
    if (self.didAttachMenuChild && self.musicMenuController) {
        BOOL showMod = !showOrig;
        self.musicMenuController.view.hidden = !showMod;
        self.musicMenuController.view.userInteractionEnabled = showMod;
        if (showMod) {
            [self.contentContainerView bringSubviewToFront:self.musicMenuController.view];
            [self.musicMenuController.view setNeedsLayout];
        }
    }
    [self.contentContainerView layoutIfNeeded];
    if (self.isAppeared) {
        UIViewController *newChild = showOrig ? self.originalMusicController : self.musicMenuController;
        if (newChild && newChild.parentViewController == self && newChild != self.visibleChildController) {
            UIViewController *oldChild = self.visibleChildController;
            if (oldChild && oldChild.parentViewController == self) {
                [oldChild beginAppearanceTransition:NO animated:NO];
                [oldChild endAppearanceTransition];
            }
            [newChild beginAppearanceTransition:YES animated:NO];
            [newChild endAppearanceTransition];
            self.visibleChildController = newChild;
        }
    }
    [self setNeedsStatusBarAppearanceUpdate];
    [self updateHeaderBackButton];
}

- (NSUInteger)stackCountForNavController:(UIViewController *)vc {
    if (!vc) return 0;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        return ((UINavigationController *)vc).viewControllers.count;
    }
    SEL selVCs = @selector(viewControllers);
    if ([vc respondsToSelector:selVCs]) {
        id vcs = ((id (*)(id, SEL))objc_msgSend)(vc, selVCs);
        if ([vcs isKindOfClass:[NSArray class]]) {
            return [(NSArray *)vcs count];
        }
    }
    if ([vc respondsToSelector:@selector(popViewControllerAnimated:)]) {
        return vc.childViewControllers.count;
    }
    return 0;
}

- (nullable UIViewController *)findActiveNavInController:(UIViewController *)vc {
    if (!vc) return nil;
    if (([vc isKindOfClass:[UINavigationController class]] ||
         [vc respondsToSelector:@selector(popViewControllerAnimated:)]) &&
        [self stackCountForNavController:vc] > 1) {
        return vc;
    }
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *found = [self findActiveNavInController:child];
        if (found) return found;
    }
    return nil;
}

- (nullable UIViewController *)activeMusicNavigationController {
    UIViewController *found = [self findActiveNavInController:self.originalMusicController];
    if (found) return found;
    if (self.navigationController && [self stackCountForNavController:self.navigationController] > 1) {
        return self.navigationController;
    }
    return nil;
}

- (void)updateHeaderBackButton {
    if (!self.headerBackButton) return;
    UIViewController *activeNav = (self.activeSegment == 0) ? [self activeMusicNavigationController] : nil;
    BOOL hasPresented = (self.activeSegment == 0) && (self.originalMusicController.presentedViewController != nil);
    BOOL canGoBack = (activeNav != nil) || hasPresented;
    self.headerBackButton.hidden = !canGoBack;
    if (activeNav && [activeNav respondsToSelector:@selector(interactivePopGestureRecognizer)]) {
        UIGestureRecognizer *gr = ((id (*)(id, SEL))objc_msgSend)(activeNav, @selector(interactivePopGestureRecognizer));
        if ([gr isKindOfClass:[UIGestureRecognizer class]]) {
            gr.enabled = YES;
        }
    }
}

- (void)headerBackTapped {
    if (self.originalMusicController.presentedViewController != nil) {
        __weak typeof(self) weakSelf = self;
        [self.originalMusicController dismissViewControllerAnimated:YES completion:^{
            [weakSelf updateHeaderBackButton];
        }];
        return;
    }
    UIViewController *nav = [self activeMusicNavigationController];
    if (!nav) return;
    NSUInteger beforeCount = [self stackCountForNavController:nav];
    if ([nav respondsToSelector:@selector(popViewControllerAnimated:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(nav, @selector(popViewControllerAnimated:), YES);
    }
    if ([self stackCountForNavController:nav] >= beforeCount) {
        NSArray *vcs = nil;
        if ([nav isKindOfClass:[UINavigationController class]]) {
            vcs = ((UINavigationController *)nav).viewControllers;
        } else if ([nav respondsToSelector:@selector(viewControllers)]) {
            id raw = ((id (*)(id, SEL))objc_msgSend)(nav, @selector(viewControllers));
            if ([raw isKindOfClass:[NSArray class]]) vcs = (NSArray *)raw;
        }
        if (vcs.count >= 2 && [nav respondsToSelector:@selector(popToViewController:animated:)]) {
            UIViewController *prevVC = vcs[vcs.count - 2];
            ((void (*)(id, SEL, id, BOOL))objc_msgSend)(nav, @selector(popToViewController:animated:), prevVC, YES);
        }
        if ([self stackCountForNavController:nav] >= beforeCount && [nav respondsToSelector:NSSelectorFromString(@"popToPreviousController")]) {
            ((void (*)(id, SEL))objc_msgSend)(nav, NSSelectorFromString(@"popToPreviousController"));
        }
        if ([self stackCountForNavController:nav] >= beforeCount && [nav respondsToSelector:@selector(popToRootViewControllerAnimated:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(nav, @selector(popToRootViewControllerAnimated:), YES);
        }
    }
    [self updateHeaderBackButton];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf updateHeaderBackButton];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.38 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf updateHeaderBackButton];
    });
}

- (void)modeSegmentChanged:(UISegmentedControl *)sender {
    [self.view endEditing:YES];
    self.activeSegment = (sender.selectedSegmentIndex == 1) ? 1 : 0;
    [[NSUserDefaults standardUserDefaults] setInteger:self.activeSegment forKey:kVKSTUnifiedLastSegmentKey];
    [self syncVisibleSegment];
}

- (void)openDownloadsTapped {
    [self.view endEditing:YES];
    VKSTDownloadsViewController *vc = [[VKSTDownloadsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)onDownloadProgressChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateDownloadsButtonAppearance];
    });
}

- (void)updateDownloadsButtonAppearance {
    if (!self.downloadsButton) return;
    NSInteger active = [VKSTMusicDownloader activeDownloadCount];
    NSInteger failed = [VKSTMusicDownloader failedDownloadCount];
    if (active > 0) {
        self.downloadsButton.tintColor = [UIColor systemOrangeColor];
    } else if (failed > 0) {
        self.downloadsButton.tintColor = [UIColor systemRedColor];
    } else {
        self.downloadsButton.tintColor = [UIColor systemBlueColor];
    }
}

- (UIViewController *)childViewControllerForStatusBarStyle {
    if (self.activeSegment == 0 && self.originalMusicController) return self.originalMusicController;
    return self.musicMenuController;
}

- (UIViewController *)childViewControllerForStatusBarHidden {
    if (self.activeSegment == 0 && self.originalMusicController) return self.originalMusicController;
    return self.musicMenuController;
}

- (id)statName {
    SEL selStat = NSSelectorFromString(@"statName");
    if (self.originalMusicController && [self.originalMusicController respondsToSelector:selStat]) {
        return ((id (*)(id, SEL))objc_msgSend)(self.originalMusicController, selStat);
    }
    return @"music";
}

- (BOOL)respondsToSelector:(SEL)aSelector {
    if ([super respondsToSelector:aSelector]) return YES;
    NSString *selName = NSStringFromSelector(aSelector);
    if (selName &&
        ([selName isEqualToString:@"statName"] ||
         [selName hasPrefix:@"dsui_"] ||
         [selName hasPrefix:@"setDsui_"] ||
         [selName hasPrefix:@"orwell"] ||
         [selName hasPrefix:@"setOrwell"] ||
         [selName isEqualToString:@"pushViewController:animated:"] ||
         [selName isEqualToString:@"popViewControllerAnimated:"] ||
         [selName isEqualToString:@"popToRootViewControllerAnimated:"] ||
         [selName isEqualToString:@"popToViewController:animated:"] ||
         [selName isEqualToString:@"setViewControllers:animated:"] ||
         [selName isEqualToString:@"viewControllers"] ||
         [selName isEqualToString:@"topViewController"] ||
         [selName isEqualToString:@"visibleViewController"] ||
         [selName isEqualToString:@"navigationBar"] ||
         [selName isEqualToString:@"interactivePopGestureRecognizer"])) {
        return self.originalMusicController && [self.originalMusicController respondsToSelector:aSelector];
    }
    return NO;
}

- (id)forwardingTargetForSelector:(SEL)aSelector {
    if (![UIViewController instancesRespondToSelector:aSelector] &&
        self.originalMusicController &&
        [self.originalMusicController respondsToSelector:aSelector]) {
        return self.originalMusicController;
    }
    return [super forwardingTargetForSelector:aSelector];
}

@end
