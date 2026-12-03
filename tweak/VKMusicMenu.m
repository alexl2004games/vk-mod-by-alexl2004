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
        cache.countLimit = 200;
    });
    return cache;
}

static void VKSTLoadImageIntoView(UIImageView *imageView, NSURL * _Nullable url) {
    imageView.image = nil;
    if (!url) return;
    UIImage *cached = [VKSTImageCache() objectForKey:url];
    if (cached) {
        imageView.image = cached;
        return;
    }
    NSURL *targetURL = [url copy];
    imageView.accessibilityIdentifier = targetURL.absoluteString;
    __weak UIImageView *weakIV = imageView;
    [[[NSURLSession sharedSession] dataTaskWithURL:targetURL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data || err) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        [VKSTImageCache() setObject:img forKey:targetURL];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *iv = weakIV;
            if (iv && [iv.accessibilityIdentifier isEqualToString:targetURL.absoluteString]) {
                iv.image = img;
            }
        });
    }] resume];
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

@interface VKSTYandexWebViewController () <WKNavigationDelegate, WKUIDelegate>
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
    if ([host containsString:@"passport.yandex"] || [host containsString:@"id.yandex"]) {
        self.didVisitPassport = YES;
    } else if (self.didVisitPassport && ([host hasSuffix:@"music.yandex.ru"] || [host hasSuffix:@"music.yandex.com"])) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self finishAndDismiss];
        });
    }
}

- (void)webView:(WKWebView *)webView
decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
    preferences:(WKWebpagePreferences *)preferences
decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))decisionHandler {
    preferences.preferredContentMode = WKContentModeMobile;
    preferences.allowsContentJavaScript = YES;
    decisionHandler(WKNavigationActionPolicyAllow, preferences);
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (!navigationAction.targetFrame) [webView loadRequest:navigationAction.request];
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
    _albums = [[VKSTMusicLibraryManager shared] listLocalAlbums];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onAutomatorChanged) name:VKSTYandexAutomatorDidChangeNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _albums = [[VKSTMusicLibraryManager shared] listLocalAlbums];
    [self.tableView reloadData];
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

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0 && [self albumsSectionIndex] == 1) {
        VKSTYandexAutomator *a = [VKSTYandexAutomator shared];
        if (a.isRunning || a.phase == VKSTYandexPhaseNeedsLogin ||
            (a.phase == VKSTYandexPhaseCompleted && a.completedPlaylistURL != nil) ||
            (a.phase == VKSTYandexPhaseFailed && _selectedAlbum != nil)) {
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
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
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
            }
            return cell;
        } else {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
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
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Нет локальных альбомов";
        cell.detailTextLabel.text = [NSString stringWithFormat:@"Поместите треки в папку «%@» или выберите папку в Библиотеке.", [VKSTMusicLibraryManager shared].selectedFolderName];
        cell.detailTextLabel.numberOfLines = 3;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    VKSTLocalAlbumFolder *alb = _albums[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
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
        if (a.isRunning) {
            [a cancel];
        } else if (a.phase == VKSTYandexPhaseNeedsLogin) {
            VKSTYandexWebViewController *web = [[VKSTYandexWebViewController alloc] initWithInitialURL:[NSURL URLWithString:@"https://music.yandex.ru/collection"]
                                                                                            folderName:[VKSTMusicLibraryManager shared].selectedFolderName
                                                                                     currentAlbumTitle:_selectedAlbum.name];
            __weak typeof(self) weakSelf = self;
            VKSTLocalAlbumFolder *resumeAlbum = _selectedAlbum;
            web.onLoginFinished = ^{
                if (resumeAlbum) {
                    [[VKSTYandexAutomator shared] uploadAlbum:resumeAlbum];
                } else {
                    [weakSelf.tableView reloadData];
                }
            };
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:web];
            nav.modalPresentationStyle = UIModalPresentationPageSheet;
            [self presentViewController:nav animated:YES completion:nil];
        } else if (a.phase == VKSTYandexPhaseCompleted && a.completedPlaylistURL) {
            [[UIApplication sharedApplication] openURL:a.completedPlaylistURL options:@{} completionHandler:nil];
        } else if (a.phase == VKSTYandexPhaseFailed && _selectedAlbum) {
            [a uploadAlbum:_selectedAlbum];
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

@interface VKSTDownloadsViewController : UITableViewController
@end

@implementation VKSTDownloadsViewController {
    NSArray<NSDictionary<NSString *, id> *> *_items;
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
    _items = [VKSTMusicDownloader downloadItems] ?: @[];
    [self.tableView reloadData];
}

- (NSArray<NSString *> *)actionKinds {
    NSMutableArray<NSString *> *kinds = [NSMutableArray array];
    if ([VKSTMusicDownloader failedDownloadCount] > 0) [kinds addObject:@"retry_all"];
    if ([VKSTMusicDownloader activeDownloadCount] > 0) [kinds addObject:@"cancel_all"];
    if (_items.count > 0 && _items.count > (NSUInteger)[VKSTMusicDownloader activeDownloadCount]) [kinds addObject:@"clear_finished"];
    return kinds;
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
        return @"Нажмите на трек с ошибкой, чтобы повторить загрузку. Нажмите на активную загрузку, чтобы отменить.";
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
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        if ([kind isEqualToString:@"retry_all"]) {
            NSInteger failed = [VKSTMusicDownloader failedDownloadCount];
            cell.textLabel.text = [NSString stringWithFormat:@"Повторить все с ошибкой (%ld)", (long)failed];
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
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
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

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = name;
    cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    cell.detailTextLabel.numberOfLines = 2;

    if ([state isEqualToString:@"downloading"]) {
        int pct = (int)lround(prog * 100.0);
        cell.detailTextLabel.text = sub.length > 0 ? [NSString stringWithFormat:@"%@ • Скачивается %d%%", sub, pct] : [NSString stringWithFormat:@"Скачивается %d%%", pct];
        cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        cell.imageView.image = [UIImage systemImageNamed:@"arrow.down.circle"];
        cell.imageView.tintColor = [UIColor systemOrangeColor];
    } else if ([state isEqualToString:@"converting"]) {
        cell.detailTextLabel.text = sub.length > 0 ? [NSString stringWithFormat:@"%@ • Сохранение…", sub] : @"Сохранение…";
        cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
        cell.imageView.image = [UIImage systemImageNamed:@"gearshape.fill"];
        cell.imageView.tintColor = [UIColor systemOrangeColor];
    } else if ([state isEqualToString:@"completed"]) {
        cell.detailTextLabel.text = sub.length > 0 ? [NSString stringWithFormat:@"%@ • Скачано", sub] : @"Скачано";
        cell.detailTextLabel.textColor = [UIColor systemGreenColor];
        cell.imageView.image = [UIImage systemImageNamed:@"checkmark.circle.fill"];
        cell.imageView.tintColor = [UIColor systemGreenColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([state isEqualToString:@"cancelled"]) {
        cell.detailTextLabel.text = canRetry ? @"Отменено • Нажмите, чтобы повторить" : @"Отменено";
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.imageView.image = [UIImage systemImageNamed:@"minus.circle"];
        cell.imageView.tintColor = [UIColor secondaryLabelColor];
    } else {
        NSString *msg = errText.length > 0 ? errText : @"Ошибка загрузки";
        cell.detailTextLabel.text = canRetry ? [NSString stringWithFormat:@"%@ • Нажмите для повтора", msg] : msg;
        cell.detailTextLabel.textColor = [UIColor systemRedColor];
        cell.imageView.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
        cell.imageView.tintColor = [UIColor systemRedColor];
    }
    return cell;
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
    } else if ([state isEqualToString:@"downloading"] || [state isEqualToString:@"converting"]) {
        [VKSTMusicDownloader cancelDownloadWithId:itemId];
        [self reloadDownloads];
    }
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
    _albums = [[VKSTMusicLibraryManager shared] listLocalAlbums];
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
    _albums = [[VKSTMusicLibraryManager shared] listLocalAlbums];
    [self.tableView reloadData];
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
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.imageView.image = [UIImage systemImageNamed:@"folder.fill"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
            cell.textLabel.text = @"Папка музыки";
            cell.detailTextLabel.text = lib.selectedFolderName;
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        } else if (indexPath.row == 1) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            cell.textLabel.text = @"Яндекс Музыка (Автозагрузка)";
            cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
            cell.detailTextLabel.text = @"Создать плейлист и загрузить локальные треки";
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            cell.imageView.image = [UIImage systemImageNamed:@"waveform.circle.fill"];
            cell.imageView.tintColor = [UIColor systemOrangeColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        } else {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"Сбросить на «Файлы → VK → VK Music»";
            cell.textLabel.textColor = [UIColor systemRedColor];
            return cell;
        }
    }

    if (_albums.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Папка пуста";
        cell.detailTextLabel.text = @"Выберите папку с вашими аудиофайлами (MP3/M4A/AAC/FLAC) для воспроизведения или загрузки в Яндекс Музыку.";
        cell.detailTextLabel.numberOfLines = 3;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    VKSTLocalAlbumFolder *alb = _albums[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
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
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
            picker.allowsMultipleSelection = NO;
            picker.delegate = self;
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
        [sheet addAction:[UIAlertAction actionWithTitle:@"Воспроизвести первый трек" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            self.onPlayLocalFile(alb.audioFiles.firstObject, alb.name);
            [self dismissSelf];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Загрузить в Яндекс Музыку" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        [[VKSTYandexAutomator shared] uploadAlbum:alb];
        VKSTYandexAutoUploadViewController *ym = [[VKSTYandexAutoUploadViewController alloc] init];
        [self.navigationController pushViewController:ym animated:YES];
    }]];
    if (alb.audioFiles.firstObject) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Поделиться файлами" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:alb.audioFiles applicationActivities:nil];
            [self presentViewController:share animated:YES completion:nil];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.firstObject) {
        [[VKSTMusicLibraryManager shared] setMusicFolderURL:urls.firstObject];
    }
}

@end

#pragma mark - VKSTVKWebLoginViewController

@interface VKSTVKWebLoginViewController : UIViewController <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic, copy, nullable) void (^onLoginFinished)(void);
@end

@implementation VKSTVKWebLoginViewController {
    WKWebView *_webView;
    UIBarButtonItem *_backBtn;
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

- (void)goBack {
    [_webView goBack];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    _backBtn.enabled = webView.canGoBack;
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (!navigationAction.targetFrame) [webView loadRequest:navigationAction.request];
    return nil;
}

- (void)doneTapped {
    void (^cb)(void) = self.onLoginFinished;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

@end

#pragma mark - VKSTMusicMenuViewController

@interface VKSTMusicMenuViewController () <UITextFieldDelegate, WKNavigationDelegate>
// Hidden WebView for VK Music catalog & audio resolution
@property (nonatomic, strong) WKWebView *hiddenWebView;

// UI
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UIButton *downloadsButton;
@property (nonatomic, strong) UITextField *searchField;
@property (nonatomic, strong) UISegmentedControl *filterControl;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong) UIStackView *contentStack;

// Mini-player UI
@property (nonatomic, strong) UIVisualEffectView *miniPlayerView;
@property (nonatomic, strong) UIImageView *miniCoverView;
@property (nonatomic, strong) UILabel *miniTitleLabel;
@property (nonatomic, strong) UILabel *miniArtistLabel;
@property (nonatomic, strong) UIButton *miniPlayPauseBtn;

// State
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
@property (nonatomic, strong) NSMutableSet<NSString *> *downloadedAlbumHrefs;

// Native AVPlayer state
@property (nonatomic, strong, nullable) AVPlayer *nativePlayer;
@property (nonatomic, copy) NSArray<VKSTMusicTrack *> *activeQueue;
@property (nonatomic, assign) NSInteger currentTrackIndex;
@property (nonatomic, copy, nullable) NSString *activeTrackId;
@property (nonatomic, assign) BOOL isTrackPlaying;
@property (nonatomic, strong, nullable) id playerEndObserver;
@property (nonatomic, strong, nullable) id audioInterruptObserver;
@property (nonatomic, strong, nullable) id audioRouteObserver;
@property (nonatomic, assign) BOOL remoteCommandsConfigured;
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
    self.downloadedAlbumHrefs = [NSMutableSet set];
    self.searchHistory = [NSMutableArray array];
    [self loadAndPruneSearchHistory];

    if (self.navigationController.viewControllers.firstObject == self && self.presentingViewController != nil) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово"
                                                                                  style:UIBarButtonItemStyleDone
                                                                                 target:self
                                                                                 action:@selector(dismissSelf)];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onDownloadProgressChanged) name:VKSTMusicDownloadProgressNotification object:nil];
    [self setupHiddenWebView];
    [self setupUI];
    [self rebuildContent];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_playerEndObserver) [[NSNotificationCenter defaultCenter] removeObserver:_playerEndObserver];
    if (_audioInterruptObserver) [[NSNotificationCenter defaultCenter] removeObserver:_audioInterruptObserver];
    if (_audioRouteObserver) [[NSNotificationCenter defaultCenter] removeObserver:_audioRouteObserver];
}

- (void)onDownloadProgressChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateDownloadsButtonAppearance];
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

- (void)setupHiddenWebView {
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.websiteDataStore = [WKWebsiteDataStore defaultDataStore];
    cfg.allowsInlineMediaPlayback = YES;
    cfg.allowsAirPlayForMediaPlayback = YES;
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    cfg.defaultWebpagePreferences.allowsContentJavaScript = YES;
    cfg.defaultWebpagePreferences.preferredContentMode = WKContentModeDesktop;

    WKUserScript *script = [[WKUserScript alloc] initWithSource:VKSTVKMusicBridgeScript()
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                               forMainFrameOnly:NO];
    [cfg.userContentController addUserScript:script];

    self.hiddenWebView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 1, 1) configuration:cfg];
    self.hiddenWebView.customUserAgent = kDesktopUA;
    self.hiddenWebView.alpha = 0.001;
    self.hiddenWebView.userInteractionEnabled = NO;
    self.hiddenWebView.navigationDelegate = self;
    [self.view addSubview:self.hiddenWebView];

    [self.hiddenWebView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://vk.com/audio"]]];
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
    self.backButton.hidden = YES;
    [topBar addArrangedSubview:self.backButton];

    // Search capsule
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

    // Yandex Music button (orange waveform icon)
    UIButton *ymBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    ymBtn.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    ymBtn.layer.cornerRadius = 17;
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
    [ymBtn addTarget:self action:@selector(openYandexAutoUpload) forControlEvents:UIControlEventTouchUpInside];
    [topBar addArrangedSubview:ymBtn];

    self.downloadsButton = [self makeCircleIconButton:@"arrow.down.circle.fill" tint:[UIColor systemBlueColor] action:@selector(openDownloads)];
    [topBar addArrangedSubview:self.downloadsButton];
    [self updateDownloadsButtonAppearance];

    UIButton *libBtn = [self makeCircleIconButton:@"folder.fill" tint:[UIColor systemBlueColor] action:@selector(openLocalLibrary)];
    [topBar addArrangedSubview:libBtn];

    // VK Web Login button
    UIButton *loginBtn = [self makeCircleIconButton:@"person.badge.key.fill" tint:[UIColor secondaryLabelColor] action:@selector(openVKWebLogin)];
    [topBar addArrangedSubview:loginBtn];

    // ScrollView + ContentStack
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

    // Floating Mini-Player
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
    self.miniPlayerView = [[UIVisualEffectView alloc] initWithEffect:blur];
    self.miniPlayerView.layer.cornerRadius = 26;
    self.miniPlayerView.layer.masksToBounds = YES;
    self.miniPlayerView.hidden = YES;
    self.miniPlayerView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.miniPlayerView];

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
    [prevBtn addTarget:self action:@selector(miniPrevTapped) forControlEvents:UIControlEventTouchUpInside];

    self.miniPlayPauseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.miniPlayPauseBtn setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    self.miniPlayPauseBtn.tintColor = [UIColor labelColor];
    [self.miniPlayPauseBtn addTarget:self action:@selector(miniToggleTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *nextBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [nextBtn setImage:[UIImage systemImageNamed:@"forward.fill"] forState:UIControlStateNormal];
    nextBtn.tintColor = [UIColor labelColor];
    [nextBtn addTarget:self action:@selector(miniNextTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *miniStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.miniCoverView, miniText, prevBtn, self.miniPlayPauseBtn, nextBtn]];
    miniStack.axis = UILayoutConstraintAxisHorizontal;
    miniStack.spacing = 10;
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

        [self.miniCoverView.widthAnchor constraintEqualToConstant:42],
        [self.miniCoverView.heightAnchor constraintEqualToConstant:42],
        [prevBtn.widthAnchor constraintEqualToConstant:30],
        [self.miniPlayPauseBtn.widthAnchor constraintEqualToConstant:34],
        [nextBtn.widthAnchor constraintEqualToConstant:30],

        [miniStack.topAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.topAnchor constant:8],
        [miniStack.bottomAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.bottomAnchor constant:-8],
        [miniStack.leadingAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.leadingAnchor constant:12],
        [miniStack.trailingAnchor constraintEqualToAnchor:self.miniPlayerView.contentView.trailingAnchor constant:-12]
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
    self.openAlbum = nil;
    self.openArtist = nil;
    self.isSearching = YES;
    self.hasSearchedOnce = YES;
    self.searchTracks = @[];
    self.searchPlaylists = @[];
    self.searchArtists = @[];
    [self rebuildContent];

    __weak typeof(self) weakSelf = self;
    [self.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmFetchSearchCatalog === 'function') ? await window.__vkmFetchSearchCatalog(q) : null;"
                                  arguments:@{@"q": query}
                                    inFrame:nil
                             inContentWorld:[WKContentWorld pageWorld]
                          completionHandler:^(id result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.isSearching = NO;
        [strongSelf.refreshControl endRefreshing];
        if ([result isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = (NSDictionary *)result;
            strongSelf.searchTracks = [strongSelf parseTracks:dict[@"tracks"]];
            strongSelf.searchPlaylists = [strongSelf parsePlaylists:dict[@"playlists"]];
            strongSelf.searchArtists = [strongSelf parseArtists:dict[@"artists"]];
        }
        [strongSelf rebuildContent];
    }];
}

- (void)openArtistProfile:(VKSTMusicArtist *)artist {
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

    __weak typeof(self) weakSelf = self;
    [self.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmFetchArtist === 'function') ? await window.__vkmFetchArtist(href, name) : null;"
                                  arguments:@{@"href": artist.href ?: @"", @"name": artist.name ?: @""}
                                    inFrame:nil
                             inContentWorld:[WKContentWorld pageWorld]
                          completionHandler:^(id result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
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
}

- (void)openAlbumPlaylist:(VKSTMusicPlaylist *)playlist {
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
    [self.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmFetchAlbum === 'function') ? await window.__vkmFetchAlbum(href) : null;"
                                  arguments:@{@"href": playlist.href ?: @""}
                                    inFrame:nil
                             inContentWorld:[WKContentWorld pageWorld]
                          completionHandler:^(id result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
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
}

- (void)downloadTrack:(VKSTMusicTrack *)track {
    if (!track || track.baseId.length == 0) return;
    NSString *albumTitle = self.openAlbum.title;
    NSString *coverStr = (track.coverURL ?: self.openAlbum.coverURL).absoluteString;
    __weak typeof(self) weakSelf = self;
    [self.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmResolveAudioURLs === 'function') ? await window.__vkmResolveAudioURLs(ids) : {};"
                                  arguments:@{@"ids": @[track.fullId ?: track.baseId]}
                                    inFrame:nil
                             inContentWorld:[WKContentWorld pageWorld]
                          completionHandler:^(id result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || ![result isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *map = (NSDictionary *)result;
        NSString *urlStr = map[track.fullId] ?: map[track.baseId];
        if (urlStr.length == 0) return;
        [strongSelf.downloadedTrackIds addObject:track.baseId];
        [strongSelf rebuildContent];
        [VKSTMusicDownloader downloadTrackWithTitle:(track.title ?: @"Трек")
                                             artist:(track.artist ?: @"")
                                              album:albumTitle
                                           coverURL:coverStr
                                          streamURL:urlStr
                                          userAgent:kDesktopUA];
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
    [self.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmResolveAudioURLs === 'function') ? await window.__vkmResolveAudioURLs(ids) : {};"
                                  arguments:@{@"ids": ids}
                                    inFrame:nil
                             inContentWorld:[WKContentWorld pageWorld]
                          completionHandler:^(id result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.downloadedAlbumHrefs removeObject:albumKey];
        if (![result isKindOfClass:[NSDictionary class]]) {
            [strongSelf rebuildContent];
            return;
        }
        NSDictionary<NSString *, NSString *> *resolved = (NSDictionary<NSString *, NSString *> *)result;
        [VKSTMusicDownloader downloadAlbumWithKey:albumKey
                                            title:(alb.title ?: @"Альбом VK")
                                           artist:(alb.artist ?: @"")
                                         coverURL:alb.coverURL.absoluteString
                                           tracks:trackDicts
                                     resolvedURLs:resolved
                                        userAgent:kDesktopUA];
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
    [c.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [weakSelf.nativePlayer play];
        weakSelf.isTrackPlaying = YES;
        [weakSelf updateMiniPlayerUI];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    [c.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [weakSelf.nativePlayer pause];
        weakSelf.isTrackPlaying = NO;
        [weakSelf updateMiniPlayerUI];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    [c.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [weakSelf miniToggleTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    [c.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [weakSelf miniNextTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    [c.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        [weakSelf miniPrevTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];
}

- (void)playLocalFileURL:(NSURL *)fileURL albumName:(NSString *)albumName {
    [self configureRemoteCommandsIfNeeded];
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    [self.nativePlayer pause];
    self.nativePlayer = [AVPlayer playerWithURL:fileURL];
    [self.nativePlayer play];
    self.isTrackPlaying = YES;
    self.miniPlayerView.hidden = NO;
    self.miniTitleLabel.text = fileURL.lastPathComponent.stringByDeletingPathExtension;
    self.miniArtistLabel.text = albumName ?: @"Локальный файл";
    self.miniCoverView.image = [UIImage systemImageNamed:@"music.note"];
    [self updateMiniPlayerUI];
}

- (void)playTrack:(VKSTMusicTrack *)track inQueue:(NSArray<VKSTMusicTrack *> *)queue {
    self.activeTrackId = track.baseId;
    self.activeQueue = queue.count > 0 ? queue : @[track];
    self.currentTrackIndex = [self.activeQueue indexOfObjectPassingTest:^BOOL(VKSTMusicTrack *obj, NSUInteger idx, BOOL *stop) {
        return [obj.baseId isEqualToString:track.baseId];
    }];
    [self configureRemoteCommandsIfNeeded];
    [self rebuildContent];

    __weak typeof(self) weakSelf = self;
    [self.hiddenWebView callAsyncJavaScript:@"return (typeof window.__vkmResolveAudioURLs === 'function') ? await window.__vkmResolveAudioURLs(ids) : {};"
                                  arguments:@{@"ids": @[track.fullId ?: track.baseId]}
                                    inFrame:nil
                             inContentWorld:[WKContentWorld pageWorld]
                          completionHandler:^(id result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || ![result isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *map = (NSDictionary *)result;
        NSString *urlStr = map[track.fullId] ?: map[track.baseId];
        NSURL *streamURL = urlStr.length > 0 ? [NSURL URLWithString:urlStr] : nil;
        if (!streamURL) return;

        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
        [[AVAudioSession sharedInstance] setActive:YES error:nil];

        if (strongSelf.playerEndObserver) {
            [[NSNotificationCenter defaultCenter] removeObserver:strongSelf.playerEndObserver];
            strongSelf.playerEndObserver = nil;
        }
        [strongSelf.nativePlayer pause];
        AVPlayerItem *item = [AVPlayerItem playerItemWithURL:streamURL];
        strongSelf.nativePlayer = [AVPlayer playerWithPlayerItem:item];
        [strongSelf.nativePlayer play];
        strongSelf.isTrackPlaying = YES;

        strongSelf.miniPlayerView.hidden = NO;
        strongSelf.miniTitleLabel.text = track.title;
        strongSelf.miniArtistLabel.text = track.artist;
        VKSTLoadImageIntoView(strongSelf.miniCoverView, track.coverURL ?: strongSelf.openAlbum.coverURL);
        [strongSelf updateMiniPlayerUI];
        [strongSelf rebuildContent];

        NSMutableDictionary *info = [@{
            MPMediaItemPropertyTitle: track.title ?: @"",
            MPMediaItemPropertyArtist: track.artist ?: @"",
            MPNowPlayingInfoPropertyPlaybackRate: @(1.0)
        } mutableCopy];
        if (strongSelf.openAlbum.title.length > 0) info[MPMediaItemPropertyAlbumTitle] = strongSelf.openAlbum.title;
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;

        strongSelf.playerEndObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:item queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf miniNextTapped];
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

    NSInteger seg = self.filterControl.selectedSegmentIndex; // 0=all, 1=artists, 2=albums, 3=tracks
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
        [self.contentStack addArrangedSubview:[self buildEmptyState:@"music.note"
                                                              title:@"Ничего не найдено"
                                                           subtitle:@"Если вход в VK Web ещё не выполнен, нажмите «Войти в VK (Web)» ниже или иконку ключа вверху."
                                                          showLogin:YES]];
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

        UIView *rowWrap = [[UIView alloc] init];
        UIControl *tapArea = [[UIControl alloc] init];
        tapArea.tag = (NSInteger)i;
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
        [addBtn setImage:[UIImage systemImageNamed:(isDownloaded ? @"checkmark.circle.fill" : @"arrow.down.circle")] forState:UIControlStateNormal];
        addBtn.tintColor = isDownloaded ? [UIColor systemGreenColor] : [UIColor systemBlueColor];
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
