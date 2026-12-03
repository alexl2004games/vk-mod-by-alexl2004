// VK Mod by alexl2004

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "VKMusicMenu.h"
#import "VKMusicDownloader.h"

static NSString *const kPrefAntiRead        = @"vkst_anti_read_enabled";
static NSString *const kPrefAntiTyping      = @"vkst_anti_typing_enabled";
static NSString *const kPrefAdBlock         = @"vkst_ad_block_enabled";
static NSString *const kPrefTelemetryBlock  = @"vkst_telemetry_block_enabled";
static NSString *const kPrefCleanMenu       = @"vkst_clean_menu_enabled";
static NSString *const kPrefHiddenTabs      = @"vkst_hidden_tab_keys";
static NSString *const kPrefDefaultTab      = @"vkst_default_tab_key";
static NSString *const kPrefReplaceMusicTab = @"vkst_replace_music_tab";
static NSString *const kPrefWelcomeShown    = @"vkst_welcome_shown_v1";
static NSString *const kPrefPostLoginShown  = @"vkst_post_login_hint_v1";
static NSString *const kOriginalBundleID    = @"com.hvosty.app";
static UINavigationController *gCustomMusicTabNav = nil;

static NSTimeInterval gAllowReadUntil       = 0;
static NSURLRequest *gLastBlockedReadReq    = nil;
static NSData *gLastBlockedReadBody         = nil;
static volatile NSInteger gBlockedReadCount       = 0;
static volatile NSInteger gBlockedTypingCount     = 0;
static volatile NSInteger gBlockedAdsCount        = 0;
static volatile NSInteger gBlockedTelemetryCount  = 0;
static volatile NSInteger gCleanedResponsesCount  = 0;

static BOOL gCachedPrefsLoaded = NO;
static BOOL gCachedAntiRead    = YES;
static BOOL gCachedAntiTyping  = YES;
static BOOL gCachedAdBlock     = YES;
static BOOL gCachedTelBlock    = YES;
static BOOL gCachedCleanMenu   = YES;

static void VKSTLoadCachedPrefsIfNeeded(void) {
    if (gCachedPrefsLoaded) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    gCachedAntiRead   = ([ud objectForKey:kPrefAntiRead] == nil)       ? YES : [ud boolForKey:kPrefAntiRead];
    gCachedAntiTyping = ([ud objectForKey:kPrefAntiTyping] == nil)     ? YES : [ud boolForKey:kPrefAntiTyping];
    gCachedAdBlock    = ([ud objectForKey:kPrefAdBlock] == nil)        ? YES : [ud boolForKey:kPrefAdBlock];
    gCachedTelBlock   = ([ud objectForKey:kPrefTelemetryBlock] == nil) ? YES : [ud boolForKey:kPrefTelemetryBlock];
    gCachedCleanMenu  = ([ud objectForKey:kPrefCleanMenu] == nil)      ? YES : [ud boolForKey:kPrefCleanMenu];
    gCachedPrefsLoaded = YES;
}

// Captured tab bar host (one of: DSUITabBarConfiguration, VATabbarController, UITabBarController)
static __weak id gTabHostObject             = nil;
static NSInteger gTabHostKind               = 0; // 1 = DSUITabBarConfiguration, 2 = UITabBarController/VATabbarController
static NSArray<UIViewController *> *gOriginalTabControllers = nil;
static NSArray<NSString *> *gOriginalTabKeys = nil;
static NSArray<NSString *> *gOriginalTabTitles = nil;
static BOOL gDidApplyDefaultTab             = NO;
static NSTimeInterval gStartupEnforceStart  = 0;
static NSTimeInterval gStartupEnforceUntil  = 0;

#pragma mark - Preferences Helpers

static BOOL VKSTAntiReadEnabled(void)       { VKSTLoadCachedPrefsIfNeeded(); return gCachedAntiRead; }
static BOOL VKSTAntiTypingEnabled(void)     { VKSTLoadCachedPrefsIfNeeded(); return gCachedAntiTyping; }
static BOOL VKSTAdBlockEnabled(void)        { VKSTLoadCachedPrefsIfNeeded(); return gCachedAdBlock; }
static BOOL VKSTTelemetryBlockEnabled(void) { VKSTLoadCachedPrefsIfNeeded(); return gCachedTelBlock; }
static BOOL VKSTCleanMenuEnabled(void)      { VKSTLoadCachedPrefsIfNeeded(); return gCachedCleanMenu; }

static BOOL VKSTReplaceMusicTabEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kPrefReplaceMusicTab];
}

static BOOL VKSTIsMusicTabAtIndex(NSUInteger idx) {
    if (idx >= gOriginalTabKeys.count || idx >= gOriginalTabTitles.count) return NO;
    NSString *key = gOriginalTabKeys[idx].lowercaseString;
    NSString *title = gOriginalTabTitles[idx].lowercaseString;
    return [key containsString:@"music"] || [key containsString:@"audio"] || [title isEqualToString:@"музыка"] || [title isEqualToString:@"music"];
}

static UIViewController *VKSTCustomMusicTabControllerForOriginal(UIViewController *origVC) {
    if (!gCustomMusicTabNav) {
        VKSTMusicMenuViewController *menu = [[VKSTMusicMenuViewController alloc] init];
        gCustomMusicTabNav = [[UINavigationController alloc] initWithRootViewController:menu];
    }
    UIImage *img = origVC.tabBarItem.image;
    UIImage *selImg = origVC.tabBarItem.selectedImage;
    NSString *title = (origVC.tabBarItem.title.length > 0) ? origVC.tabBarItem.title : @"Музыка";
    if (!img) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
        img = [UIImage systemImageNamed:@"music.note" withConfiguration:cfg] ?: [UIImage systemImageNamed:@"music.note"];
        selImg = img;
    }
    UITabBarItem *item = [[UITabBarItem alloc] initWithTitle:title image:img selectedImage:(selImg ?: img)];
    item.accessibilityLabel = title;
    gCustomMusicTabNav.tabBarItem = item;
    gCustomMusicTabNav.viewControllers.firstObject.tabBarItem = item;

    // Copy VK's native DSUITabBarItemConfiguration (JREEFalcon) so the dock renders the Music icon
    SEL selGetDsui = NSSelectorFromString(@"dsui_tabBarItemConfiguration");
    SEL selSetDsui = NSSelectorFromString(@"setDsui_tabBarItemConfiguration:");
    if ([origVC respondsToSelector:selGetDsui] && [gCustomMusicTabNav respondsToSelector:selSetDsui]) {
        id dsuiItem = ((id (*)(id, SEL))objc_msgSend)(origVC, selGetDsui);
        if (!dsuiItem && [origVC isKindOfClass:[UINavigationController class]]) {
            UIViewController *root = ((UINavigationController *)origVC).viewControllers.firstObject;
            if ([root respondsToSelector:selGetDsui]) {
                dsuiItem = ((id (*)(id, SEL))objc_msgSend)(root, selGetDsui);
            }
        }
        if (!dsuiItem && origVC.childViewControllers.count > 0) {
            UIViewController *child = origVC.childViewControllers.firstObject;
            if ([child respondsToSelector:selGetDsui]) {
                dsuiItem = ((id (*)(id, SEL))objc_msgSend)(child, selGetDsui);
            }
        }
        if (dsuiItem) {
            ((void (*)(id, SEL, id))objc_msgSend)(gCustomMusicTabNav, selSetDsui, dsuiItem);
            UIViewController *customRoot = gCustomMusicTabNav.viewControllers.firstObject;
            if ([customRoot respondsToSelector:selSetDsui]) {
                ((void (*)(id, SEL, id))objc_msgSend)(customRoot, selSetDsui, dsuiItem);
            }
        }
    }
    return gCustomMusicTabNav;
}

static NSSet<NSString *> *VKSTHiddenTabKeys(void) {
    NSArray<NSString *> *arr = [[NSUserDefaults standardUserDefaults] stringArrayForKey:kPrefHiddenTabs];
    return arr ? [NSSet setWithArray:arr] : [NSSet set];
}

static void VKSTSetTabHidden(NSString *key, BOOL hidden) {
    NSMutableSet<NSString *> *set = [VKSTHiddenTabKeys() mutableCopy];
    if (hidden) {
        [set addObject:key];
    } else {
        [set removeObject:key];
    }
    [[NSUserDefaults standardUserDefaults] setObject:set.allObjects forKey:kPrefHiddenTabs];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static NSString *VKSTDefaultTabKey(void) {
    return [[NSUserDefaults standardUserDefaults] stringForKey:kPrefDefaultTab] ?: @"";
}

static void VKSTSetDefaultTabKey(NSString *key) {
    [[NSUserDefaults standardUserDefaults] setObject:(key ?: @"") forKey:kPrefDefaultTab];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static NSString *VKSTFriendlyNameForStatName(NSString *stat) {
    if (stat.length == 0) return nil;
    NSString *s = stat.lowercaseString;
    if ([s containsString:@"feed"] || [s containsString:@"news"] || [s isEqualToString:@"home"]) return @"Главная";
    if ([s containsString:@"im"] || [s containsString:@"messag"] || [s containsString:@"chat"]) return @"Мессенджер";
    if ([s containsString:@"hub"] || [s containsString:@"service"] || [s containsString:@"superapp"]) return @"Сервисы";
    if ([s containsString:@"clip"]) return @"Клипы";
    if ([s containsString:@"video"]) return @"Видео";
    if ([s containsString:@"music"] || [s containsString:@"audio"]) return @"Музыка";
    if ([s containsString:@"profile"]) return @"Профиль";
    if ([s containsString:@"friend"]) return @"Друзья";
    if ([s containsString:@"group"] || [s containsString:@"communit"]) return @"Сообщества";
    if ([s containsString:@"menu"] || [s containsString:@"more"]) return @"Меню";
    if ([s containsString:@"discover"] || [s containsString:@"search"]) return @"Обзор";
    if ([s containsString:@"call"]) return @"Звонки";
    return nil;
}

static NSString *VKSTStatNameForController(UIViewController *vc) {
    if ([vc respondsToSelector:NSSelectorFromString(@"statName")]) {
        id val = ((id (*)(id, SEL))objc_msgSend)(vc, NSSelectorFromString(@"statName"));
        if ([val isKindOfClass:[NSString class]] && [(NSString *)val length] > 0) {
            return (NSString *)val;
        }
    }
    return nil;
}

static NSString *VKSTTitleForController(UIViewController *vc, NSUInteger idx) {
    NSString *title = vc.tabBarItem.title;
    if (title.length == 0) title = vc.title;
    if (title.length == 0) title = vc.navigationItem.title;
    if (title.length == 0 && [vc isKindOfClass:[UINavigationController class]]) {
        UIViewController *root = ((UINavigationController *)vc).viewControllers.firstObject;
        title = root.tabBarItem.title ?: root.navigationItem.title ?: root.title;
    }
    if (title.length == 0 && vc.childViewControllers.count > 0) {
        UIViewController *child = vc.childViewControllers.firstObject;
        title = child.tabBarItem.title ?: child.navigationItem.title ?: child.title;
    }
    if (title.length == 0) title = vc.tabBarItem.accessibilityLabel;
    if (title.length == 0) {
        NSString *stat = VKSTStatNameForController(vc);
        title = VKSTFriendlyNameForStatName(stat) ?: stat;
    }
    if (title.length == 0) {
        title = VKSTFriendlyNameForStatName(NSStringFromClass(vc.class));
    }
    if (title.length == 0) title = [NSString stringWithFormat:@"Вкладка %lu", (unsigned long)(idx + 1)];
    return title;
}

static NSString *VKSTKeyForController(UIViewController *vc, NSUInteger idx) {
    NSString *stat = VKSTStatNameForController(vc);
    if (stat.length > 0) return [NSString stringWithFormat:@"stat_%@", stat];
    NSString *aid = vc.tabBarItem.accessibilityIdentifier;
    if (aid.length > 0) return aid;
    NSString *title = VKSTTitleForController(vc, idx);
    return [NSString stringWithFormat:@"tab_%lu_%@", (unsigned long)idx, title];
}

#pragma mark - Request Inspection (Strict /method/ Only — Never Touches Auth/Login)

static BOOL VKSTDataContainsMethod(NSData *body, NSString *methodName) {
    if (body.length == 0 || body.length > 65536) return NO;
    NSString *bodyStr = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    if (bodyStr.length == 0) return NO;
    return [bodyStr rangeOfString:methodName options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static BOOL VKSTIsAuthURL(NSURL *url) {
    NSString *h = url.host.lowercaseString ?: @"";
    NSString *p = url.path.lowercaseString ?: @"";
    return [h hasPrefix:@"id.vk."] || [h hasPrefix:@"oauth.vk."] || [h hasPrefix:@"login.vk."] ||
           [h hasPrefix:@"connect.vk."] || [h hasPrefix:@"pass.vk."] ||
           [h containsString:@"captcha"] || [p containsString:@"/method/auth."] ||
           [p containsString:@"/method/oauth."] || [p containsString:@"/method/captcha."] ||
           [p containsString:@"/method/account.validate"] || [p containsString:@"/method/account.check"] ||
           [p hasPrefix:@"/oauth/"] || [p hasPrefix:@"/login"] || [p hasPrefix:@"/auth"];
}

static BOOL VKSTHostMatches(NSString *host, NSArray<NSString *> *domains) {
    for (NSString *d in domains) {
        if ([host isEqualToString:d] || [host hasSuffix:[@"." stringByAppendingString:d]]) return YES;
    }
    return NO;
}

static NSString *VKSTExtractMethod(NSURL *url) {
    NSString *p = url.path ?: @"";
    NSRange r = [p rangeOfString:@"/method/" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) return nil;
    NSString *m = [p substringFromIndex:NSMaxRange(r)];
    NSRange sl = [m rangeOfString:@"/"];
    return (sl.location != NSNotFound ? [m substringToIndex:sl.location] : m).lowercaseString;
}

static BOOL VKSTShouldBlockRequest(NSURLRequest *request, NSData *extraBody, BOOL *isReadOut, BOOL *isTypingOut, BOOL *isEmptyListOut) {
    if (isReadOut) *isReadOut = NO;
    if (isTypingOut) *isTypingOut = NO;
    if (isEmptyListOut) *isEmptyListOut = NO;
    NSURL *url = request.URL;
    if (!url || VKSTIsAuthURL(url)) return NO;

    NSString *host = url.host.lowercaseString ?: @"";
    NSString *path = url.path.lowercaseString ?: @"";
    NSString *abs  = url.absoluteString.lowercaseString ?: @"";

    if (VKSTTelemetryBlockEnabled()) {
        static NSArray<NSString *> *sTelHosts;
        static dispatch_once_t onceT;
        dispatch_once(&onceT, ^{
            sTelHosts = @[
                @"vk-analytics.ru", @"apptracer.ru", @"mytracker.com", @"tracker-api.my.com",
                @"top-fwz1.mail.ru", @"radar.imgsmail.ru", @"stat.mail.ru", @"trk.mail.ru",
                @"stats.vk-portal.net", @"pixel.vk.com", @"pixel.vk.ru", @"telemetry.vk.ru",
                @"stat.vk.ru", @"log.vk.ru", @"metrics.vk.ru", @"sentry.io", @"crashlytics.com",
                @"app-measurement.com", @"google-analytics.com", @"appmetrica.yandex.ru",
                @"mc.yandex.ru", @"adjust.com", @"appsflyer.com", @"tns-counter.ru"
            ];
        });
        if (VKSTHostMatches(host, sTelHosts)) {
            __atomic_fetch_add(&gBlockedTelemetryCount, 1, __ATOMIC_RELAXED);
            return YES;
        }
    }

    if (VKSTAdBlockEnabled()) {
        static NSArray<NSString *> *sAdHosts;
        static dispatch_once_t onceA;
        dispatch_once(&onceA, ^{
            sAdHosts = @[
                @"ad.mail.ru", @"ads.vk.com", @"ads.vk.ru", @"r.my.com", @"target.my.com",
                @"rs.mail.ru", @"ad.adriver.ru", @"an.yandex.ru", @"adfox.ru",
                @"doubleclick.net", @"googlesyndication.com", @"r.vk.ru", @"r.vk.com"
            ];
        });
        if (VKSTHostMatches(host, sAdHosts) ||
            (([host containsString:@"vk.com"] || [host containsString:@"vk.ru"]) &&
             ([path containsString:@"/ads_pixel"] || [abs containsString:@"ad_events="]))) {
            __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
            return YES;
        }
    }

    if (!([host containsString:@"vk.com"] || [host containsString:@"vk.ru"] || [host containsString:@"vk.me"])) return NO;
    NSString *method = VKSTExtractMethod(url);
    if (method.length == 0) return NO;

    NSData *body = extraBody ?: request.HTTPBody;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    if (VKSTAntiReadEnabled() && now > gAllowReadUntil &&
        ([abs containsString:@"messages.markasread"] || VKSTDataContainsMethod(body, @"messages.markAsRead"))) {
        @synchronized([NSProcessInfo processInfo]) {
            gLastBlockedReadReq = [request copy];
            gLastBlockedReadBody = [body copy];
        }
        if (isReadOut) *isReadOut = YES;
        return YES;
    }
    if (VKSTAntiTypingEnabled() &&
        ([abs containsString:@"messages.setactivity"] || VKSTDataContainsMethod(body, @"messages.setActivity"))) {
        if (isTypingOut) *isTypingOut = YES;
        return YES;
    }

    if (VKSTTelemetryBlockEnabled()) {
        static NSArray<NSString *> *sTelPrefixes;
        static dispatch_once_t onceTP;
        dispatch_once(&onceTP, ^{
            sTelPrefixes = @[
                @"statevents.", @"stats.track", @"stats.send", @"benchmark.",
                @"analytics.", @"telemetry.", @"metrics.", @"onelog.", @"orwell.",
                @"account.track", @"video.track", @"audio.track", @"stories.track",
                @"clips.track", @"newsfeed.track", @"superapp.track", @"ads.track"
            ];
        });
        for (NSString *p in sTelPrefixes) {
            if ([method hasPrefix:p]) {
                __atomic_fetch_add(&gBlockedTelemetryCount, 1, __ATOMIC_RELAXED);
                return YES;
            }
        }
    }

    if (VKSTAdBlockEnabled()) {
        static NSSet<NSString *> *sAdMethods;
        static dispatch_once_t onceAM;
        dispatch_once(&onceAM, ^{
            sAdMethods = [NSSet setWithArray:@[
                @"account.getbanners", @"audio.getadparams", @"video.getads", @"stories.getads",
                @"newsfeed.getads", @"clips.getads", @"apps.getcatalogbanners",
                @"superapp.getbanners", @"superapp.getpromobanners"
            ]];
        });
        if ([method hasPrefix:@"ads."] || [method hasPrefix:@"adsint."] || [sAdMethods containsObject:method]) {
            __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
            if ([method containsString:@"banners"] && isEmptyListOut) *isEmptyListOut = YES;
            return YES;
        }
    }

    if (VKSTCleanMenuEnabled()) {
        static NSSet<NSString *> *sMenuMethods;
        static dispatch_once_t onceMM;
        dispatch_once(&onceMM, ^{
            sMenuMethods = [NSSet setWithArray:@[
                @"superapp.getwidgets", @"superapp.getminiwidgets", @"superapp.getrecommendedapps",
                @"superapp.getminiapps", @"superapp.getrecs", @"superapp.getexplorewidgets",
                @"widgets.getsuperappwidgets"
            ]];
        });
        if ([sMenuMethods containsObject:method]) {
            __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
            if (isEmptyListOut) *isEmptyListOut = YES;
            return YES;
        }
    }

    return NO;
}

static BOOL VKSTShouldFilterResponseURL(NSURL *url) {
    if (!url || VKSTIsAuthURL(url)) return NO;
    if (!VKSTAdBlockEnabled() && !VKSTTelemetryBlockEnabled() && !VKSTCleanMenuEnabled()) return NO;
    NSString *method = VKSTExtractMethod(url);
    if (method.length == 0) return NO;
    static NSArray<NSString *> *sFilterPrefixes;
    static dispatch_once_t onceFP;
    dispatch_once(&onceFP, ^{
        sFilterPrefixes = @[
            @"newsfeed.", @"wall.", @"stories.", @"video.", @"clips.", @"audio.",
            @"account.", @"superapp.", @"menu.", @"execute", @"catalog.", @"discover.", @"market."
        ];
    });
    for (NSString *p in sFilterPrefixes) {
        if ([method hasPrefix:p]) return YES;
    }
    return NO;
}

static BOOL VKSTIsTruthy(id v) {
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v boolValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v lowercaseString];
        return [s isEqualToString:@"1"] || [s isEqualToString:@"true"];
    }
    return NO;
}

static BOOL VKSTIsAdDict(NSDictionary *d) {
    if (VKSTIsTruthy(d[@"marked_as_ads"]) || VKSTIsTruthy(d[@"is_ad"]) ||
        VKSTIsTruthy(d[@"is_ads"]) || VKSTIsTruthy(d[@"is_advertisement"])) return YES;
    id tObj = d[@"type"];
    if ([tObj isKindOfClass:[NSString class]]) {
        static NSSet<NSString *> *sAdTypes;
        static dispatch_once_t onceAT;
        dispatch_once(&onceAT, ^{
            sAdTypes = [NSSet setWithArray:@[
                @"ads", @"ad", @"ads_block", @"feed_ads", @"story_ad", @"stories_ad", @"video_ad",
                @"audio_ad", @"clips_ad", @"market_ad", @"promo_banner", @"info_banner", @"ad_banner",
                @"catalog_banner", @"promo_button", @"vk_pay_banner", @"vk_combo_banner",
                @"subscription_banner", @"recommended_app", @"recommended_mini_app"
            ]];
        });
        if ([sAdTypes containsObject:[(NSString *)tObj lowercaseString]]) return YES;
    }
    static NSArray<NSString *> *sAdMarkers;
    static dispatch_once_t onceMk;
    dispatch_once(&onceMk, ^{
        sAdMarkers = @[@"ad_data", @"ad_data_impression", @"advertiser_info_url", @"ad_marker"];
    });
    for (NSString *k in sAdMarkers) {
        id v = d[k];
        if (([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) ||
            ([v isKindOfClass:[NSDictionary class]] && [(NSDictionary *)v count] > 0)) return YES;
    }
    return NO;
}

static void VKSTSanitizeJSON(id obj, BOOL ads, BOOL tel, BOOL menu, BOOL *mod, NSInteger depth) {
    if (!obj || depth > 14) return;
    static NSArray<NSString *> *sAdDelKeys, *sAdArrKeys, *sMenuArrKeys, *sMenuDelKeys;
    static dispatch_once_t onceKeys;
    dispatch_once(&onceKeys, ^{
        sAdDelKeys = @[
            @"audio_ad_params", @"video_ads", @"video_ads_info", @"stories_ads",
            @"feed_ads", @"clips_ads", @"ads_block", @"ad_data", @"ad_data_impression",
            @"ad_events", @"promo_banner", @"info_banner", @"ad_banner",
            @"subscription_banner", @"stats_pixels", @"ad_pixels"
        ];
        sAdArrKeys = @[@"banners", @"promo_banners", @"info_banners", @"ad_banners", @"catalog_banners", @"ads"];
        sMenuArrKeys = @[
            @"widgets", @"mini_widgets", @"universal_widgets", @"explore_widgets",
            @"promo_widgets", @"recommended_apps", @"recommended_mini_apps",
            @"mini_apps", @"featured_apps", @"recs", @"recommendations", @"coupons", @"fintech"
        ];
        sMenuDelKeys = @[@"greeting", @"snow", @"vkvideo_banner", @"birthday_present"];
    });

    if ([obj isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *d = obj;
        BOOL isMenu = menu || (VKSTCleanMenuEnabled() && (d[@"menu"] || d[@"superapp_menu"]) && (d[@"widgets"] || d[@"mini_widgets"]));
        if (ads) {
            for (NSString *k in sAdDelKeys) {
                if (d[k]) { [d removeObjectForKey:k]; *mod = YES; }
            }
            for (NSString *k in sAdArrKeys) {
                if ([d[k] isKindOfClass:[NSArray class]] && [(NSArray *)d[k] count] > 0) {
                    d[k] = [NSMutableArray array]; *mod = YES;
                }
            }
        }
        if (tel) {
            if (VKSTIsTruthy(d[@"need_my_tracker"])) { d[@"need_my_tracker"] = @NO; *mod = YES; }
            if (VKSTIsTruthy(d[@"needMyTracker"]))   { d[@"needMyTracker"] = @NO; *mod = YES; }
        }
        if (isMenu) {
            for (NSString *k in sMenuArrKeys) {
                if ([d[k] isKindOfClass:[NSArray class]] && [(NSArray *)d[k] count] > 0) {
                    d[k] = [NSMutableArray array]; *mod = YES;
                }
            }
            for (NSString *k in sMenuDelKeys) {
                if (d[k]) { [d removeObjectForKey:k]; *mod = YES; }
            }
        }
        for (NSString *k in [d.allKeys copy]) {
            id val = d[k];
            if ([val isKindOfClass:[NSMutableDictionary class]] || [val isKindOfClass:[NSMutableArray class]]) {
                VKSTSanitizeJSON(val, ads, tel, isMenu, mod, depth + 1);
            }
        }
    } else if ([obj isKindOfClass:[NSMutableArray class]]) {
        NSMutableArray *arr = obj;
        NSMutableIndexSet *rm = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 0; i < arr.count; i++) {
            id it = arr[i];
            if ([it isKindOfClass:[NSMutableDictionary class]] && ads && VKSTIsAdDict(it)) {
                [rm addIndex:i];
            } else if ([it isKindOfClass:[NSMutableDictionary class]] || [it isKindOfClass:[NSMutableArray class]]) {
                VKSTSanitizeJSON(it, ads, tel, menu, mod, depth + 1);
            }
        }
        if (rm.count > 0) { [arr removeObjectsAtIndexes:rm]; *mod = YES; }
    }
}

static NSData *VKSTFilterResponseData(NSData *data, NSURLRequest *req, NSData *extraBody) {
    if (data.length < 2 || data.length > 8 * 1024 * 1024 || !req.URL || VKSTIsAuthURL(req.URL)) return data;
    const uint8_t *b = (const uint8_t *)data.bytes;
    NSUInteger i = 0;
    while (i < data.length && b[i] <= 0x20) i++;
    if (i >= data.length || b[i] != '{') return data;
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    if (![json isKindOfClass:[NSMutableDictionary class]]) return data;
    NSString *m = VKSTExtractMethod(req.URL) ?: @"";
    BOOL isMenu = VKSTCleanMenuEnabled() && ([m containsString:@"superapp"] || [m hasPrefix:@"menu."] ||
                  VKSTDataContainsMethod(extraBody ?: req.HTTPBody, @"superapp"));
    BOOL mod = NO;
    VKSTSanitizeJSON(json, VKSTAdBlockEnabled(), VKSTTelemetryBlockEnabled(), isMenu, &mod, 0);
    if (!mod) return data;
    NSData *out = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
    if (out.length > 0) { __atomic_fetch_add(&gCleanedResponsesCount, 1, __ATOMIC_RELAXED); return out; }
    return data;
}

#pragma mark - Fake Dummy Task for Blocked Stealth Requests (No NSURLProtocol Needed)

@interface VKSTBlockedDataTask : NSURLSessionDataTask
@property (nonatomic, copy) NSURLRequest *vkst_request;
@property (nonatomic, strong) NSURLResponse *vkst_response;
@property (nonatomic, copy) void (^vkst_onResume)(void);
@property (nonatomic, assign) NSURLSessionTaskState vkst_state;
@property (nonatomic, assign) NSUInteger vkst_taskId;
@property (nonatomic, assign) float vkst_priority;
@property (nonatomic, copy) NSString *vkst_desc;
@end

@implementation VKSTBlockedDataTask

- (instancetype)initWithRequest:(NSURLRequest *)req response:(NSURLResponse *)resp onResume:(void (^)(void))onResume {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (self = [super init]) {
#pragma clang diagnostic pop
        static NSUInteger sNextId = 900000;
        _vkst_taskId = ++sNextId;
        _vkst_request = [req copy];
        _vkst_response = resp;
        _vkst_onResume = [onResume copy];
        _vkst_state = NSURLSessionTaskStateSuspended;
        _vkst_priority = NSURLSessionTaskPriorityDefault;
    }
    return self;
}

- (NSUInteger)taskIdentifier { return self.vkst_taskId; }
- (NSURLRequest *)originalRequest { return self.vkst_request; }
- (NSURLRequest *)currentRequest { return self.vkst_request; }
- (NSURLResponse *)response { return self.vkst_response; }
- (NSError *)error { return nil; }
- (NSURLSessionTaskState)state { return self.vkst_state; }
- (float)priority { return self.vkst_priority; }
- (void)setPriority:(float)priority { self.vkst_priority = priority; }
- (NSString *)taskDescription { return self.vkst_desc; }
- (void)setTaskDescription:(NSString *)taskDescription { self.vkst_desc = [taskDescription copy]; }

- (void)resume {
    if (self.vkst_state != NSURLSessionTaskStateSuspended) return;
    self.vkst_state = NSURLSessionTaskStateRunning;
    void (^block)(void) = self.vkst_onResume;
    self.vkst_onResume = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (block) block();
        self.vkst_state = NSURLSessionTaskStateCompleted;
    });
}

- (void)cancel {
    self.vkst_state = NSURLSessionTaskStateCanceling;
    self.vkst_onResume = nil;
}

- (void)suspend {}

@end

static NSHTTPURLResponse *VKSTFakeOKResponse(NSURL *url, NSUInteger length) {
    NSDictionary *headers = @{
        @"Content-Type": @"application/json; charset=utf-8",
        @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)length]
    };
    return [[NSHTTPURLResponse alloc] initWithURL:(url ?: [NSURL URLWithString:@"https://api.vk.ru/method/"])
                                       statusCode:200
                                      HTTPVersion:@"HTTP/1.1"
                                     headerFields:headers];
}

static NSData *VKSTFakePayload(BOOL emptyList) {
    return emptyList
        ? [@"{\"response\":{\"items\":[],\"widgets\":[],\"count\":0}}" dataUsingEncoding:NSUTF8StringEncoding]
        : [@"{\"response\":1}" dataUsingEncoding:NSUTF8StringEncoding];
}

static NSURLSessionDataTask *VKSTCreateFakeCompletionTask(
    NSURLRequest *request,
    BOOL emptyList,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    NSData *payload = VKSTFakePayload(emptyList);
    NSHTTPURLResponse *resp = VKSTFakeOKResponse(request.URL, payload.length);
    return [[VKSTBlockedDataTask alloc] initWithRequest:request response:resp onResume:^{
        if (completionHandler) {
            completionHandler(payload, resp, nil);
        }
    }];
}

static NSURLSessionDataTask *VKSTCreateFakeDelegateTask(NSURLSession *session, NSURLRequest *request, BOOL emptyList) {
    NSData *payload = VKSTFakePayload(emptyList);
    NSHTTPURLResponse *resp = VKSTFakeOKResponse(request.URL, payload.length);
    __block VKSTBlockedDataTask *task = nil;
    task = [[VKSTBlockedDataTask alloc] initWithRequest:request response:resp onResume:^{
        id<NSURLSessionDataDelegate> del = (id<NSURLSessionDataDelegate>)session.delegate;
        NSOperationQueue *q = session.delegateQueue ?: [NSOperationQueue mainQueue];
        [q addOperationWithBlock:^{
            if ([del respondsToSelector:@selector(URLSession:dataTask:didReceiveResponse:completionHandler:)]) {
                [del URLSession:session dataTask:task didReceiveResponse:resp completionHandler:^(NSURLSessionResponseDisposition disposition) {
                    if (disposition == NSURLSessionResponseAllow) {
                        if ([del respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)]) {
                            [del URLSession:session dataTask:task didReceiveData:payload];
                        }
                    }
                    if ([del respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
                        [del URLSession:session task:task didCompleteWithError:nil];
                    }
                }];
            } else {
                if ([del respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)]) {
                    [del URLSession:session dataTask:task didReceiveData:payload];
                }
                if ([del respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
                    [del URLSession:session task:task didCompleteWithError:nil];
                }
            }
        }];
    }];
    return task;
}

#pragma mark - NSURLSession Swizzles (Clean, Auth-Safe)

static NSURLSessionDataTask *(*gOrigDataTaskWithReq)(id, SEL, NSURLRequest *) = NULL;
static NSURLSessionDataTask *VKST_dataTaskWithRequest(NSURLSession *self, SEL _cmd, NSURLRequest *request) {
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, nil, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return VKSTCreateFakeDelegateTask(self, request, isEmptyList);
    }
    return gOrigDataTaskWithReq(self, _cmd, request);
}

static NSURLSessionDataTask *(*gOrigDataTaskWithReqCompletion)(id, SEL, NSURLRequest *, void (^)(NSData *, NSURLResponse *, NSError *)) = NULL;
static NSURLSessionDataTask *VKST_dataTaskWithRequestCompletion(
    NSURLSession *self,
    SEL _cmd,
    NSURLRequest *request,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, nil, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return VKSTCreateFakeCompletionTask(request, isEmptyList, completionHandler);
    }
    if (completionHandler && VKSTShouldFilterResponseURL(request.URL)) {
        NSURLRequest *rc = [request copy];
        void (^orig)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
        return gOrigDataTaskWithReqCompletion(self, _cmd, request, ^(NSData *d, NSURLResponse *r, NSError *e) {
            orig((!e && d.length) ? VKSTFilterResponseData(d, rc, nil) : d, r, e);
        });
    }
    return gOrigDataTaskWithReqCompletion(self, _cmd, request, completionHandler);
}

static NSURLSessionUploadTask *(*gOrigUploadTaskWithReqData)(id, SEL, NSURLRequest *, NSData *) = NULL;
static NSURLSessionUploadTask *VKST_uploadTaskWithRequestFromData(NSURLSession *self, SEL _cmd, NSURLRequest *request, NSData *bodyData) {
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, bodyData, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return (NSURLSessionUploadTask *)VKSTCreateFakeDelegateTask(self, request, isEmptyList);
    }
    return gOrigUploadTaskWithReqData(self, _cmd, request, bodyData);
}

static NSURLSessionUploadTask *(*gOrigUploadTaskWithReqDataCompletion)(id, SEL, NSURLRequest *, NSData *, void (^)(NSData *, NSURLResponse *, NSError *)) = NULL;
static NSURLSessionUploadTask *VKST_uploadTaskWithRequestFromDataCompletion(
    NSURLSession *self,
    SEL _cmd,
    NSURLRequest *request,
    NSData *bodyData,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, bodyData, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return (NSURLSessionUploadTask *)VKSTCreateFakeCompletionTask(request, isEmptyList, completionHandler);
    }
    if (completionHandler && VKSTShouldFilterResponseURL(request.URL)) {
        NSURLRequest *rc = [request copy];
        NSData *bc = [bodyData copy];
        void (^orig)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
        return gOrigUploadTaskWithReqDataCompletion(self, _cmd, request, bodyData, ^(NSData *d, NSURLResponse *r, NSError *e) {
            orig((!e && d.length) ? VKSTFilterResponseData(d, rc, bc) : d, r, e);
        });
    }
    return gOrigUploadTaskWithReqDataCompletion(self, _cmd, request, bodyData, completionHandler);
}

#pragma mark - Sideloadly Bundle ID Spoof (Keeps com.hvosty.app for VK Auth)

static NSString *(*gOrigBundleIdentifier)(id, SEL) = NULL;
static NSString *VKST_bundleIdentifier(NSBundle *self, SEL _cmd) {
    NSString *orig = gOrigBundleIdentifier ? gOrigBundleIdentifier(self, _cmd) : nil;
    if (self == [NSBundle mainBundle] && [orig hasPrefix:@"com.hvosty.app."]) {
        return kOriginalBundleID;
    }
    return orig;
}

static id (*gOrigObjectForInfoKey)(id, SEL, NSString *) = NULL;
static id VKST_objectForInfoDictionaryKey(NSBundle *self, SEL _cmd, NSString *key) {
    id val = gOrigObjectForInfoKey ? gOrigObjectForInfoKey(self, _cmd, key) : nil;
    if (self == [NSBundle mainBundle] && [key isEqualToString:@"CFBundleIdentifier"]) {
        if ([val isKindOfClass:[NSString class]] && [(NSString *)val hasPrefix:@"com.hvosty.app."]) {
            return kOriginalBundleID;
        }
    }
    return val;
}

#pragma mark - Tab Bar Capture, Filtering & Default Tab (DSUITabBar + VATabbar + UITabBarController)

static id (*gOrigDSUIInit)(id, SEL, NSArray *, NSInteger) = NULL;
static void (*gOrigDSUISetVCs)(id, SEL, NSArray *) = NULL;
static void (*gOrigDSUISetSelectedIndex)(id, SEL, NSInteger) = NULL;
static void (*gOrigUITabSetVCsAnim)(id, SEL, NSArray *, BOOL) = NULL;
static void (*gOrigUITabSetVCs)(id, SEL, NSArray *) = NULL;
static void (*gOrigUITabSetSelectedIndex)(id, SEL, NSUInteger) = NULL;
static void (*gOrigVATabSetSelectedIndex)(id, SEL, NSUInteger) = NULL;
static void (*gOrigVATabDidSelect)(id, SEL, id, NSInteger) = NULL;

static void VKSTRecordOriginalTabs(id host, NSInteger kind, NSArray<UIViewController *> *vcs) {
    if (vcs.count < 2) return;
    gTabHostObject = host;
    gTabHostKind = kind;
    gOriginalTabControllers = [vcs copy];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:vcs.count];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:vcs.count];
    for (NSUInteger i = 0; i < vcs.count; i++) {
        [keys addObject:VKSTKeyForController(vcs[i], i)];
        [titles addObject:VKSTTitleForController(vcs[i], i)];
    }
    gOriginalTabKeys = [keys copy];
    gOriginalTabTitles = [titles copy];
}

static NSArray<UIViewController *> *VKSTBuildFilteredTabs(NSInteger *defaultIndexOut) {
    if (defaultIndexOut) *defaultIndexOut = NSNotFound;
    if (gOriginalTabControllers.count == 0) return @[];

    NSSet<NSString *> *hidden = VKSTHiddenTabKeys();
    NSMutableArray<UIViewController *> *filtered = [NSMutableArray array];
    NSMutableArray<NSString *> *filteredKeys = [NSMutableArray array];

    BOOL replaceMusic = VKSTReplaceMusicTabEnabled();
    for (NSUInteger i = 0; i < gOriginalTabControllers.count; i++) {
        NSString *key = gOriginalTabKeys[i];
        if (![hidden containsObject:key]) {
            UIViewController *vc = gOriginalTabControllers[i];
            if (replaceMusic && VKSTIsMusicTabAtIndex(i)) {
                vc = VKSTCustomMusicTabControllerForOriginal(vc);
            }
            [filtered addObject:vc];
            [filteredKeys addObject:key];
        }
    }

    NSUInteger minTabs = MIN((NSUInteger)2, gOriginalTabControllers.count);
    if (filtered.count < minTabs) {
        for (NSUInteger i = 0; i < gOriginalTabControllers.count && filtered.count < minTabs; i++) {
            NSString *k = gOriginalTabKeys[i];
            if (![filteredKeys containsObject:k]) {
                UIViewController *vc = gOriginalTabControllers[i];
                if (replaceMusic && VKSTIsMusicTabAtIndex(i)) {
                    vc = VKSTCustomMusicTabControllerForOriginal(vc);
                }
                [filtered addObject:vc];
                [filteredKeys addObject:k];
            }
        }
    }

    NSString *defKey = VKSTDefaultTabKey();
    if (defKey.length > 0 && defaultIndexOut) {
        NSUInteger idx = [filteredKeys indexOfObject:defKey];
        if (idx != NSNotFound && idx < filtered.count) {
            *defaultIndexOut = (NSInteger)idx;
        }
    }
    return filtered;
}

static NSInteger VKSTStartupEnforcedIndex(void) {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now >= gStartupEnforceUntil) return NSNotFound;
    NSInteger defIdx = NSNotFound;
    VKSTBuildFilteredTabs(&defIdx);
    return defIdx;
}

static void VKSTStartDefaultTabEnforcementWindow(void) {
    NSInteger defIdx = NSNotFound;
    VKSTBuildFilteredTabs(&defIdx);
    if (defIdx != NSNotFound) {
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (gStartupEnforceStart == 0) gStartupEnforceStart = now;
        gStartupEnforceUntil = now + 3.5;
    }
}

static void VKSTApplySelectedIndexDirect(id host, NSInteger kind, NSInteger idx) {
    if (!host || idx == NSNotFound || idx < 0) return;
    if (kind == 1) {
        if (gOrigDSUISetSelectedIndex) {
            gOrigDSUISetSelectedIndex(host, NSSelectorFromString(@"setSelectedIndex:"), idx);
        } else {
            SEL selIdx = NSSelectorFromString(@"setSelectedIndex:");
            if ([host respondsToSelector:selIdx]) {
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(host, selIdx, idx);
            }
        }
    } else if (kind == 2) {
        UITabBarController *tbc = (UITabBarController *)host;
        if ((NSUInteger)idx < tbc.viewControllers.count) {
            tbc.selectedIndex = (NSUInteger)idx;
        }
    }
}

static void VKSTApplyTabBarPreferences(BOOL selectDefaultIfNeeded) {
    id host = gTabHostObject;
    if (!host || gOriginalTabControllers.count == 0) return;

    NSInteger defIdx = NSNotFound;
    NSArray<UIViewController *> *filtered = VKSTBuildFilteredTabs(&defIdx);
    if (filtered.count == 0) return;

    if (gTabHostKind == 1 && gOrigDSUISetVCs) {
        gOrigDSUISetVCs(host, NSSelectorFromString(@"setViewControllers:"), filtered);
    } else if (gTabHostKind == 2 && gOrigUITabSetVCsAnim) {
        gOrigUITabSetVCsAnim(host, @selector(setViewControllers:animated:), filtered, NO);
    }

    if (selectDefaultIfNeeded && defIdx != NSNotFound && defIdx < (NSInteger)filtered.count) {
        VKSTApplySelectedIndexDirect(host, gTabHostKind, defIdx);
        __weak id weakHost = host;
        NSInteger kind = gTabHostKind;
        dispatch_async(dispatch_get_main_queue(), ^{
            VKSTApplySelectedIndexDirect(weakHost, kind, defIdx);
        });
        for (NSNumber *delay in @[@0.35, @1.1]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if ([[NSDate date] timeIntervalSince1970] < gStartupEnforceUntil) {
                    VKSTApplySelectedIndexDirect(weakHost, kind, defIdx);
                }
            });
        }
    }
}

static id VKST_DSUI_initWithViewControllers(id self, SEL _cmd, NSArray<UIViewController *> *vcs, NSInteger selectedIndex) {
    NSArray<UIViewController *> *toPass = vcs;
    NSInteger idxToPass = selectedIndex;

    if ([vcs isKindOfClass:[NSArray class]] && vcs.count >= 2) {
        VKSTRecordOriginalTabs(self, 1, vcs);
        NSInteger defIdx = NSNotFound;
        toPass = VKSTBuildFilteredTabs(&defIdx);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
            if (defIdx != NSNotFound && defIdx < (NSInteger)toPass.count) {
                idxToPass = defIdx;
            } else if (idxToPass >= (NSInteger)toPass.count) {
                idxToPass = 0;
            }
        } else if (idxToPass >= (NSInteger)toPass.count) {
            idxToPass = 0;
        }
    }
    id inst = gOrigDSUIInit(self, _cmd, toPass, idxToPass);
    if (inst && vcs.count >= 2) {
        gTabHostObject = inst;
        gTabHostKind = 1;
    }
    return inst;
}

static void VKST_DSUI_setViewControllers(id self, SEL _cmd, NSArray<UIViewController *> *vcs) {
    if ([vcs isKindOfClass:[NSArray class]] && vcs.count >= 2) {
        VKSTRecordOriginalTabs(self, 1, vcs);
        BOOL inWindow = ([[NSDate date] timeIntervalSince1970] < gStartupEnforceUntil);
        BOOL shouldSelectDefault = (!gDidApplyDefaultTab || inWindow);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
        }
        VKSTApplyTabBarPreferences(shouldSelectDefault);
        return;
    }
    if (gOrigDSUISetVCs) {
        gOrigDSUISetVCs(self, _cmd, vcs);
    }
}

static void VKST_DSUI_setSelectedIndex(id self, SEL _cmd, NSInteger idx) {
    NSInteger enforced = VKSTStartupEnforcedIndex();
    if (enforced != NSNotFound) {
        idx = enforced;
    }
    if (gOrigDSUISetSelectedIndex) {
        gOrigDSUISetSelectedIndex(self, _cmd, idx);
    }
}

static void VKST_UITab_setViewControllersAnimated(UITabBarController *self, SEL _cmd, NSArray<UIViewController *> *vcs, BOOL animated) {
    if ([vcs isKindOfClass:[NSArray class]] && vcs.count >= 2) {
        VKSTRecordOriginalTabs(self, 2, vcs);
        BOOL inWindow = ([[NSDate date] timeIntervalSince1970] < gStartupEnforceUntil);
        BOOL shouldSelectDefault = (!gDidApplyDefaultTab || inWindow);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
        }
        VKSTApplyTabBarPreferences(shouldSelectDefault);
        return;
    }
    if (gOrigUITabSetVCsAnim) {
        gOrigUITabSetVCsAnim(self, _cmd, vcs, animated);
    }
}

static void VKST_UITab_setViewControllers(UITabBarController *self, SEL _cmd, NSArray<UIViewController *> *vcs) {
    if ([vcs isKindOfClass:[NSArray class]] && vcs.count >= 2) {
        VKSTRecordOriginalTabs(self, 2, vcs);
        BOOL inWindow = ([[NSDate date] timeIntervalSince1970] < gStartupEnforceUntil);
        BOOL shouldSelectDefault = (!gDidApplyDefaultTab || inWindow);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
        }
        VKSTApplyTabBarPreferences(shouldSelectDefault);
        return;
    }
    if (gOrigUITabSetVCs) {
        gOrigUITabSetVCs(self, _cmd, vcs);
    }
}

static void VKST_UITab_setSelectedIndex(UITabBarController *self, SEL _cmd, NSUInteger idx) {
    NSInteger enforced = VKSTStartupEnforcedIndex();
    if (enforced != NSNotFound && (NSUInteger)enforced < self.viewControllers.count) {
        idx = (NSUInteger)enforced;
    }
    if (gOrigUITabSetSelectedIndex) {
        gOrigUITabSetSelectedIndex(self, _cmd, idx);
    }
}

static void VKST_VATab_setSelectedIndex(id self, SEL _cmd, NSUInteger idx) {
    NSInteger enforced = VKSTStartupEnforcedIndex();
    if (enforced != NSNotFound) {
        idx = (NSUInteger)enforced;
    }
    if (gOrigVATabSetSelectedIndex) {
        gOrigVATabSetSelectedIndex(self, _cmd, idx);
    }
}

static void VKSTRegisterDockTap(void);

static void VKST_VATab_didSelectItem(id self, SEL _cmd, id tabbar, NSInteger idx) {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - gStartupEnforceStart > 1.5) {
        gStartupEnforceUntil = 0; // Реальный тап пользователя после инициализации
        VKSTRegisterDockTap();
    }
    if (gOrigVATabDidSelect) {
        gOrigVATabDidSelect(self, _cmd, tabbar, idx);
    }
}

// Fallback scanner in case tab bar was created before settings opened
static void VKSTDiscoverTabControllerIfNeeded(void) {
    if (gOriginalTabKeys.count > 0) return;
    UIWindow *keyWindow = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { keyWindow = w; break; }
        }
        if (keyWindow) break;
    }
    if (!keyWindow.rootViewController) return;

    NSMutableArray<UIViewController *> *queue = [NSMutableArray arrayWithObject:keyWindow.rootViewController];
    while (queue.count > 0) {
        UIViewController *vc = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tbc = (UITabBarController *)vc;
            if (tbc.viewControllers.count >= 2) {
                VKSTRecordOriginalTabs(tbc, 2, tbc.viewControllers);
                return;
            }
        }
        if (vc.childViewControllers.count > 0) {
            [queue addObjectsFromArray:vc.childViewControllers];
        }
        if (vc.presentedViewController) {
            [queue addObject:vc.presentedViewController];
        }
    }
}

#pragma mark - Diagnostic Logs Screen

@interface VKSTLogsViewController : UIViewController
@property (nonatomic, strong) UITextView *textView;
@end

@implementation VKSTLogsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Диагностические логи";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    UIBarButtonItem *copyBtn = [[UIBarButtonItem alloc] initWithTitle:@"Копировать"
                                                                style:UIBarButtonItemStyleDone
                                                               target:self
                                                               action:@selector(copyLogs:)];
    UIBarButtonItem *shareBtn = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                                              target:self
                                                                              action:@selector(shareLogs:)];
    self.navigationItem.rightBarButtonItems = @[copyBtn, shareBtn];

    UITextView *tv = [[UITextView alloc] init];
    tv.editable = NO;
    tv.selectable = YES;
    tv.alwaysBounceVertical = YES;
    tv.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    tv.textColor = [UIColor labelColor];
    tv.backgroundColor = [UIColor secondarySystemBackgroundColor];
    tv.textContainerInset = UIEdgeInsetsMake(12, 10, 16, 10);
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView = tv;
    [self.view addSubview:tv];

    UIButton *refreshBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [refreshBtn setTitle:@"Обновить" forState:UIControlStateNormal];
    refreshBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [refreshBtn addTarget:self action:@selector(reloadLogs) forControlEvents:UIControlEventTouchUpInside];

    UIButton *clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [clearBtn setTitle:@"Очистить" forState:UIControlStateNormal];
    [clearBtn setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [clearBtn addTarget:self action:@selector(clearLogs) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[refreshBtn, clearBtn]];
    bar.axis = UILayoutConstraintAxisHorizontal;
    bar.distribution = UIStackViewDistributionFillEqually;
    bar.spacing = 12;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:bar];

    [NSLayoutConstraint activateConstraints:@[
        [tv.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [tv.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-8],
        [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [bar.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8],
        [bar.heightAnchor constraintEqualToConstant:40]
    ]];

    [self reloadLogs];
}

- (void)reloadLogs {
    NSString *text = [VKSTLogger formattedLogText];
    self.textView.text = text;
    if (text.length > 0) {
        NSRange end = NSMakeRange(text.length - 1, 1);
        [self.textView scrollRangeToVisible:end];
    }
}

- (void)copyLogs:(UIBarButtonItem *)sender {
    [UIPasteboard generalPasteboard].string = [VKSTLogger formattedLogText];
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    sender.title = @"Скопировано";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        sender.title = @"Копировать";
    });
}

- (void)shareLogs:(id)sender {
    NSString *text = [VKSTLogger formattedLogText];
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[text] applicationActivities:nil];
    if (avc.popoverPresentationController && [sender isKindOfClass:[UIBarButtonItem class]]) {
        avc.popoverPresentationController.barButtonItem = (UIBarButtonItem *)sender;
    }
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)clearLogs {
    [VKSTLogger clear];
    [self reloadLogs];
}

@end

#pragma mark - Mod Settings Screen

@interface VKStealthSettingsViewController : UITableViewController
@end

@implementation VKStealthSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    VKSTDiscoverTabControllerIfNeeded();
    self.title = @"Настройки мода";
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithTitle:@"Готово"
                                             style:UIBarButtonItemStyleDone
                                            target:self
                                            action:@selector(dismissSelf)];
    }
    [self setupCreditsFooter];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (void)setupCreditsFooter {
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    NSString *shortVer = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *buildVer = info[@"CFBundleVersion"] ?: @"1";

    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 96)];
    UILabel *verLbl = [[UILabel alloc] init];
    verLbl.text = [NSString stringWithFormat:@"ВКонтакте %@ (%@)\nMod by alexl2004 v1.1", shortVer, buildVer];
    verLbl.font = [UIFont systemFontOfSize:13];
    verLbl.textColor = [UIColor secondaryLabelColor];
    verLbl.textAlignment = NSTextAlignmentCenter;
    verLbl.numberOfLines = 2;

    UIButton *ghBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [ghBtn setTitle:@"github.com/alexl2004games" forState:UIControlStateNormal];
    ghBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [ghBtn addTarget:self action:@selector(openGitHub) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:@[verLbl, ghBtn]];
    st.axis = UILayoutConstraintAxisVertical;
    st.alignment = UIStackViewAlignmentCenter;
    st.spacing = 4;
    st.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:st];
    [NSLayoutConstraint activateConstraints:@[
        [st.topAnchor constraintEqualToAnchor:footer.topAnchor constant:12],
        [st.centerXAnchor constraintEqualToAnchor:footer.centerXAnchor],
        [st.leadingAnchor constraintGreaterThanOrEqualToAnchor:footer.leadingAnchor constant:16],
        [st.trailingAnchor constraintLessThanOrEqualToAnchor:footer.trailingAnchor constant:-16]
    ]];
    self.tableView.tableFooterView = footer;
}

- (void)openGitHub {
    NSURL *u = [NSURL URLWithString:@"https://github.com/alexl2004games"];
    if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 6;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"Музыка";
        case 1: return @"Невидимка";
        case 2: return @"Приватность";
        case 3: return @"Нижняя панель";
        case 4: return @"Вкладка при запуске";
        case 5: return @"Диагностика";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"Поиск музыки, скачивание треков и альбомов в «Файлы» и выгрузка в Яндекс Музыку.";
        case 1: return @"Собеседник не видит статус прочтения и набор текста. При включённой нечиталке в открытом диалоге появляется кнопка с глазом — нажмите её, чтобы отметить чат прочитанным.";
        case 2: return @"Отключает отправку аналитики и трекеров. Реклама, баннеры и лишние виджеты в «Меню» отключены по умолчанию.";
        case 3: return @"Выключенные вкладки скрываются из нижней панели. Остаётся минимум две вкладки.";
        case 4: return @"Эта вкладка будет открываться сразу после запуска приложения. Настройки мода всегда открываются 5 быстрыми нажатиями на любую вкладку внизу.";
        case 5: return @"По умолчанию выключено. Включите запись перед воспроизведением проблемы, затем скопируйте или откройте подробные логи.";
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 2;
        case 1: return 2;
        case 2: return 1;
        case 3: return MAX((NSInteger)gOriginalTabKeys.count, 1);
        case 4: return MAX((NSInteger)gOriginalTabKeys.count, 1);
        case 5: return ([VKSTLogger entryCount] > 0) ? 3 : 2;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Открыть музыкальное меню";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.imageView.image = [UIImage systemImageNamed:@"music.note"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            cell.textLabel.text = @"Заменить вкладку «Музыка»";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = VKSTReplaceMusicTabEnabled();
            [sw addTarget:self action:@selector(toggleReplaceMusicTab:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
    } else if (indexPath.section == 1) {
        UISwitch *sw = [[UISwitch alloc] init];
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Нечиталка";
            sw.on = VKSTAntiReadEnabled();
            [sw addTarget:self action:@selector(toggleAntiRead:) forControlEvents:UIControlEventValueChanged];
        } else {
            cell.textLabel.text = @"Неписалка";
            sw.on = VKSTAntiTypingEnabled();
            [sw addTarget:self action:@selector(toggleAntiTyping:) forControlEvents:UIControlEventValueChanged];
        }
        cell.accessoryView = sw;
    } else if (indexPath.section == 2) {
        cell.textLabel.text = @"Отключить телеметрию";
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = VKSTTelemetryBlockEnabled();
        [sw addTarget:self action:@selector(toggleTelemetryBlock:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    } else if (indexPath.section == 3) {
        if (gOriginalTabKeys.count == 0) {
            cell.textLabel.text = @"Вкладки ещё не загружены";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
        } else {
            NSString *key = gOriginalTabKeys[indexPath.row];
            NSString *title = gOriginalTabTitles[indexPath.row];
            BOOL isHidden = [VKSTHiddenTabKeys() containsObject:key];
            cell.textLabel.text = title;
            UISwitch *sw = [[UISwitch alloc] init];
            sw.tag = indexPath.row;
            sw.on = !isHidden;
            [sw addTarget:self action:@selector(toggleTabVisibility:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
    } else if (indexPath.section == 4) {
        if (gOriginalTabKeys.count == 0) {
            cell.textLabel.text = @"Вкладки ещё не загружены";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            NSString *currentDef = VKSTDefaultTabKey();
            NSString *key = gOriginalTabKeys[indexPath.row];
            cell.textLabel.text = gOriginalTabTitles[indexPath.row];
            BOOL selected = (currentDef.length > 0) ? [currentDef isEqualToString:key] : (indexPath.row == 0);
            cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        }
    } else if (indexPath.section == 5) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Запись логов";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [VKSTLogger isEnabled];
            [sw addTarget:self action:@selector(toggleDiagLogging:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else if (indexPath.row == 1) {
            NSInteger count = [VKSTLogger entryCount];
            cell.textLabel.text = @"Открыть логи";
            cell.detailTextLabel.text = count > 0 ? [NSString stringWithFormat:@"%ld зап.", (long)count] : @"Пусто";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            cell.textLabel.text = @"Скопировать все логи";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.imageView.image = [UIImage systemImageNamed:@"doc.on.doc"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 0) {
        VKSTMusicMenuViewController *menu = [[VKSTMusicMenuViewController alloc] init];
        if (self.navigationController) {
            [self.navigationController pushViewController:menu animated:YES];
        } else {
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:menu];
            nav.modalPresentationStyle = UIModalPresentationPageSheet;
            [self presentViewController:nav animated:YES completion:nil];
        }
    } else if (indexPath.section == 4) {
        if (indexPath.row < (NSInteger)gOriginalTabKeys.count) {
            NSString *key = gOriginalTabKeys[indexPath.row];
            VKSTSetDefaultTabKey(key);
            VKSTSetTabHidden(key, NO);
            VKSTApplyTabBarPreferences(YES);
            [tableView reloadData];
        }
    } else if (indexPath.section == 5) {
        if (indexPath.row == 1) {
            VKSTLogsViewController *logsVC = [[VKSTLogsViewController alloc] init];
            if (self.navigationController) {
                [self.navigationController pushViewController:logsVC animated:YES];
            } else {
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:logsVC];
                nav.modalPresentationStyle = UIModalPresentationPageSheet;
                [self presentViewController:nav animated:YES completion:nil];
            }
        } else if (indexPath.row == 2) {
            [UIPasteboard generalPasteboard].string = [VKSTLogger formattedLogText];
            UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            [h impactOccurred];
            UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
            if (cell) {
                cell.textLabel.text = @"Скопировано в буфер";
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    cell.textLabel.text = @"Скопировать все логи";
                });
            }
        }
    }
}

- (void)toggleDiagLogging:(UISwitch *)sender {
    [VKSTLogger setEnabled:sender.isOn];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:5] withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)toggleReplaceMusicTab:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefReplaceMusicTab];
    VKSTApplyTabBarPreferences(NO);
}

- (void)toggleAntiRead:(UISwitch *)sender {
    gCachedAntiRead = sender.isOn;
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefAntiRead];
}

- (void)toggleAntiTyping:(UISwitch *)sender {
    gCachedAntiTyping = sender.isOn;
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefAntiTyping];
}

- (void)toggleTelemetryBlock:(UISwitch *)sender {
    gCachedTelBlock = sender.isOn;
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefTelemetryBlock];
}

- (void)toggleTabVisibility:(UISwitch *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)gOriginalTabKeys.count) return;
    NSString *key = gOriginalTabKeys[idx];

    if (!sender.isOn) {
        NSInteger visibleCount = (NSInteger)gOriginalTabKeys.count - (NSInteger)VKSTHiddenTabKeys().count;
        if (visibleCount <= 2) {
            sender.on = YES;
            return;
        }
    }

    VKSTSetTabHidden(key, !sender.isOn);
    VKSTApplyTabBarPreferences(NO);
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:4] withRowAnimation:UITableViewRowAnimationNone];
}

@end

#pragma mark - VK Settings Screen Injection (Button in NavBar + Native Row Card)

@interface VKSTSettingsInjector : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)openStealthFromSender:(id)sender;
- (void)openMusicMenuFromSender:(id)sender;
- (void)markDialogReadFromSender:(id)sender;
- (void)handleDockTap:(UITapGestureRecognizer *)gr;
@end

static __weak UIViewController *gLastSettingsHostVC = nil;
static __weak UIViewController *gLastDialogVC = nil;

@implementation VKSTSettingsInjector

+ (instancetype)shared {
    static VKSTSettingsInjector *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[VKSTSettingsInjector alloc] init]; });
    return inst;
}

- (void)presentController:(UIViewController *)vc {
    UIViewController *host = gLastSettingsHostVC;
    BOOL navBarVisible = (host.navigationController != nil &&
                          !host.navigationController.navigationBarHidden &&
                          !host.navigationController.navigationBar.hidden &&
                          host.navigationController.navigationBar.alpha > 0.1);
    if (navBarVisible) {
        [host.navigationController pushViewController:vc animated:YES];
    } else if (host) {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [host presentViewController:nav animated:YES completion:nil];
    }
}

- (void)openStealthFromSender:(id)sender {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self presentController:[[VKStealthSettingsViewController alloc] init]];
    });
}

- (void)openMusicMenuFromSender:(id)sender {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self presentController:[[VKSTMusicMenuViewController alloc] init]];
    });
}

- (void)markDialogReadFromSender:(id)sender {
    gAllowReadUntil = [[NSDate date] timeIntervalSince1970] + 8.0;
    UIViewController *dlg = gLastDialogVC;
    if (dlg) {
        [dlg viewDidAppear:NO];
    }
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
    if ([sender isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)sender;
        [btn setImage:[UIImage systemImageNamed:@"eye.fill"] forState:UIControlStateNormal];
        btn.tintColor = [UIColor systemGreenColor];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [btn setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
            btn.tintColor = [UIColor labelColor];
        });
    } else if ([sender isKindOfClass:[UIBarButtonItem class]]) {
        UIBarButtonItem *item = (UIBarButtonItem *)sender;
        item.image = [UIImage systemImageNamed:@"eye.fill"];
        item.tintColor = [UIColor systemGreenColor];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            item.image = [UIImage systemImageNamed:@"eye"];
            item.tintColor = nil;
        });
    }
}

- (void)handleDockTap:(UITapGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateEnded) {
        VKSTRegisterDockTap();
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

@end

static NSInteger gDockTapCount = 0;
static NSTimeInterval gLastDockTapTime = 0;
static BOOL gDidAttachDockRecognizer = NO;

static UIWindow *VKSTFindKeyWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) return w;
        }
    }
    return nil;
}

static void VKSTPresentStealthSettingsFromAnywhere(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *kw = VKSTFindKeyWindow();
        UIViewController *top = kw.rootViewController;
        while (top.presentedViewController) {
            top = top.presentedViewController;
        }
        if (!top) return;
        if ([top isKindOfClass:[VKStealthSettingsViewController class]]) return;
        if ([top isKindOfClass:[UINavigationController class]]) {
            UIViewController *root = ((UINavigationController *)top).viewControllers.firstObject;
            if ([root isKindOfClass:[VKStealthSettingsViewController class]]) return;
        }
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[VKStealthSettingsViewController alloc] init]];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:nav animated:YES completion:nil];
    });
}

static void VKSTRegisterDockTap(void) {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - gLastDockTapTime < 0.08) return; // Антидребезг при двойном срабатывании
    if (now - gLastDockTapTime <= 0.65) {
        gDockTapCount++;
    } else {
        gDockTapCount = 1;
    }
    gLastDockTapTime = now;
    if (gDockTapCount >= 5) {
        gDockTapCount = 0;
        gLastDockTapTime = 0;
        VKSTPresentStealthSettingsFromAnywhere();
    }
}

static void VKSTAttachDockTapInTree(UIView *v, NSInteger depth) {
    if (!v || depth > 8) return;
    NSString *cls = NSStringFromClass(v.class).lowercaseString;
    BOOL isTabBar = [v isKindOfClass:[UITabBar class]] ||
                    ([cls containsString:@"tabbar"] && v.bounds.size.height > 30 && v.bounds.size.height < 130 && v.bounds.size.width > 120);
    if (isTabBar) {
        if (objc_getAssociatedObject(v, "vkst_dock_5tap") == nil) {
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:[VKSTSettingsInjector shared]
                                                                                  action:@selector(handleDockTap:)];
            tap.cancelsTouchesInView = NO;
            tap.delaysTouchesBegan = NO;
            tap.delaysTouchesEnded = NO;
            tap.delegate = [VKSTSettingsInjector shared];
            [v addGestureRecognizer:tap];
            objc_setAssociatedObject(v, "vkst_dock_5tap", tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        gDidAttachDockRecognizer = YES;
        return;
    }
    for (UIView *sub in v.subviews) {
        VKSTAttachDockTapInTree(sub, depth + 1);
    }
}

static void VKSTAttachDockTapIfNeeded(void) {
    if (gDidAttachDockRecognizer) return;
    UIWindow *kw = VKSTFindKeyWindow();
    if (kw) VKSTAttachDockTapInTree(kw, 0);
}

static BOOL VKSTHasSettingsHeaderLabel(UIView *view, UIView *root, NSInteger depth) {
    if (!view || view.hidden || view.alpha < 0.05 || depth > 7) return NO;
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *txt = ((UILabel *)view).text;
        if ([txt isEqualToString:@"Настройки"] || [txt isEqualToString:@"Settings"]) {
            CGRect f = [view convertRect:view.bounds toView:root];
            if (f.origin.y >= 0 && f.origin.y < 180) {
                return YES;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        if (VKSTHasSettingsHeaderLabel(sub, root, depth + 1)) return YES;
    }
    return NO;
}

static BOOL VKSTIsVKSettingsScreen(UIViewController *vc) {
    if (!vc || [vc isKindOfClass:[VKStealthSettingsViewController class]]) return NO;
    if ([vc isKindOfClass:[UINavigationController class]] || [vc isKindOfClass:[UITabBarController class]]) return NO;

    NSString *title = (vc.navigationItem.title.length > 0 ? vc.navigationItem.title : vc.title) ?: @"";
    if ([title isEqualToString:@"Настройки"] || [title isEqualToString:@"Settings"]) {
        return YES;
    }
    if (vc.isViewLoaded && VKSTHasSettingsHeaderLabel(vc.view, vc.view, 0)) {
        return YES;
    }
    return NO;
}

static void VKSTInjectIntoSettingsScreen(UIViewController *vc) {
    gLastSettingsHostVC = vc;

    // 1. Standard UINavigationBar button (old design)
    if (objc_getAssociatedObject(vc, "vkst_nav_injected") == nil) {
        UIImage *icon = [UIImage systemImageNamed:@"eye.slash.fill"];
        UIBarButtonItem *item = icon
            ? [[UIBarButtonItem alloc] initWithImage:icon
                                               style:UIBarButtonItemStylePlain
                                              target:[VKSTSettingsInjector shared]
                                              action:@selector(openStealthFromSender:)]
            : [[UIBarButtonItem alloc] initWithTitle:@"Stealth"
                                               style:UIBarButtonItemStylePlain
                                              target:[VKSTSettingsInjector shared]
                                              action:@selector(openStealthFromSender:)];
        item.accessibilityLabel = @"Настройки мода";
        UIImage *musicIcon = [UIImage systemImageNamed:@"music.note"];
        UIBarButtonItem *musicItem = musicIcon
            ? [[UIBarButtonItem alloc] initWithImage:musicIcon
                                               style:UIBarButtonItemStylePlain
                                              target:[VKSTSettingsInjector shared]
                                              action:@selector(openMusicMenuFromSender:)]
            : [[UIBarButtonItem alloc] initWithTitle:@"Музыка"
                                               style:UIBarButtonItemStylePlain
                                              target:[VKSTSettingsInjector shared]
                                              action:@selector(openMusicMenuFromSender:)];
        musicItem.accessibilityLabel = @"Музыкальное меню";
        if (vc.navigationItem.rightBarButtonItems.count > 0) {
            NSMutableArray *items = [vc.navigationItem.rightBarButtonItems mutableCopy];
            [items insertObject:item atIndex:0];
            [items insertObject:musicItem atIndex:1];
            vc.navigationItem.rightBarButtonItems = items;
        } else {
            vc.navigationItem.rightBarButtonItems = @[item, musicItem];
        }
        objc_setAssociatedObject(vc, "vkst_nav_injected", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // 2. Custom header buttons (new design where UINavigationBar is hidden/custom)
    BOOL navBarHidden = (!vc.navigationController ||
                         vc.navigationController.navigationBarHidden ||
                         vc.navigationController.navigationBar.hidden ||
                         vc.navigationController.navigationBar.alpha < 0.1);
    BOOL hasCustomHeader = VKSTHasSettingsHeaderLabel(vc.view, vc.view, 0);

    if (navBarHidden || hasCustomHeader) {
        UIButton *existing = objc_getAssociatedObject(vc, "vkst_newdesign_btn");
        if (!existing) {
            UIButton *btn = nil;
            UIButton *musicBtn = nil;
            if (@available(iOS 15.0, *)) {
                UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
                cfg.image = [UIImage systemImageNamed:@"eye.slash.fill"
                                    withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium]];
                cfg.baseForegroundColor = [UIColor labelColor];
                cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 6);
                btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];

                UIButtonConfiguration *mcfg = [UIButtonConfiguration plainButtonConfiguration];
                mcfg.image = [UIImage systemImageNamed:@"music.note"
                                     withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium]];
                mcfg.baseForegroundColor = [UIColor labelColor];
                mcfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 6);
                musicBtn = [UIButton buttonWithConfiguration:mcfg primaryAction:nil];
            } else {
                btn = [UIButton buttonWithType:UIButtonTypeSystem];
                [btn setImage:[UIImage systemImageNamed:@"eye.slash.fill"] forState:UIControlStateNormal];
                btn.tintColor = [UIColor labelColor];
                musicBtn = [UIButton buttonWithType:UIButtonTypeSystem];
                [musicBtn setImage:[UIImage systemImageNamed:@"music.note"] forState:UIControlStateNormal];
                musicBtn.tintColor = [UIColor labelColor];
            }
            btn.accessibilityLabel = @"Настройки мода";
            btn.translatesAutoresizingMaskIntoConstraints = NO;
            [btn addTarget:[VKSTSettingsInjector shared]
                    action:@selector(openStealthFromSender:)
          forControlEvents:UIControlEventTouchUpInside];

            musicBtn.accessibilityLabel = @"Музыкальное меню";
            musicBtn.translatesAutoresizingMaskIntoConstraints = NO;
            [musicBtn addTarget:[VKSTSettingsInjector shared]
                         action:@selector(openMusicMenuFromSender:)
               forControlEvents:UIControlEventTouchUpInside];

            [vc.view addSubview:btn];
            [vc.view addSubview:musicBtn];
            [NSLayoutConstraint activateConstraints:@[
                [btn.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor constant:4],
                [btn.trailingAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
                [btn.widthAnchor constraintEqualToConstant:40],
                [btn.heightAnchor constraintEqualToConstant:40],
                [musicBtn.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor constant:4],
                [musicBtn.trailingAnchor constraintEqualToAnchor:btn.leadingAnchor constant:-4],
                [musicBtn.widthAnchor constraintEqualToConstant:40],
                [musicBtn.heightAnchor constraintEqualToConstant:40]
            ]];
            objc_setAssociatedObject(vc, "vkst_newdesign_btn", btn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(vc, "vkst_newdesign_music_btn", musicBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            existing = btn;
        }
        [vc.view bringSubviewToFront:existing];
        UIButton *existingMusic = objc_getAssociatedObject(vc, "vkst_newdesign_music_btn");
        if (existingMusic) [vc.view bringSubviewToFront:existingMusic];
    }
}

static NSSet<NSString *> *VKSTMenuServiceTitles(void) {
    static NSSet *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [NSSet setWithArray:@[
            @"Друзья", @"Сообщества", @"Музыка", @"Клипы", @"Видео", @"Маркет", @"Настройки",
            @"Игры", @"Стикеры", @"Знакомства", @"Подарки", @"Билеты", @"Погода", @"Ещё",
            @"Friends", @"Communities", @"Music", @"Clips", @"Video", @"Market", @"Settings"
        ]];
    });
    return s;
}

static BOOL VKSTSubHasServiceLabel(UIView *v, NSInteger depth) {
    if (!v || depth > 6) return NO;
    if ([v isKindOfClass:[UILabel class]] && [VKSTMenuServiceTitles() containsObject:((UILabel *)v).text ?: @""]) return YES;
    for (UIView *sub in v.subviews) if (VKSTSubHasServiceLabel(sub, depth + 1)) return YES;
    return NO;
}

static void VKSTCollectMenuLabels(UIView *v, NSMutableSet *outSet, NSInteger depth) {
    if (!v || v.hidden || v.alpha < 0.05 || depth > 8) return;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text;
        if (t.length > 0 && [VKSTMenuServiceTitles() containsObject:t]) [outSet addObject:t];
    }
    for (UIView *sub in v.subviews) VKSTCollectMenuLabels(sub, outSet, depth + 1);
}

static UIScrollView *VKSTFindMenuScrollView(UIView *v, NSInteger depth) {
    if (!v || depth > 7) return nil;
    if ([v isKindOfClass:[UIScrollView class]] && v.bounds.size.height > 300 && v.bounds.size.width > 250) {
        NSMutableSet *f = [NSMutableSet set];
        VKSTCollectMenuLabels(v, f, 0);
        if (f.count >= 4) return (UIScrollView *)v;
    }
    for (UIView *sub in v.subviews) {
        UIScrollView *r = VKSTFindMenuScrollView(sub, depth + 1);
        if (r) return r;
    }
    return nil;
}

static BOOL VKSTHasMenuHeader(UIView *v, UIView *root, NSInteger depth) {
    if (!v || v.hidden || v.alpha < 0.05 || depth > 7) return NO;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text;
        if ([t isEqualToString:@"Меню"] || [t isEqualToString:@"Menu"] ||
            [t isEqualToString:@"Сервисы"] || [t isEqualToString:@"Services"]) {
            CGRect f = [v convertRect:v.bounds toView:root];
            if (f.origin.y >= 0 && f.origin.y < 180) return YES;
        }
    }
    for (UIView *sub in v.subviews) if (VKSTHasMenuHeader(sub, root, depth + 1)) return YES;
    return NO;
}

static void VKSTApplyCleanMenu(UIScrollView *sv) {
    if (!sv) return;
    CGFloat maxY = 0;
    NSInteger rows = 0;
    for (UIView *sub in sv.subviews) {
        if (sub.bounds.size.width <= 12 && [sub isKindOfClass:[UIImageView class]]) continue;
        CGRect f = sub.frame;
        if (f.size.height > 20 && f.size.height <= 74 && f.size.width > 80 && VKSTSubHasServiceLabel(sub, 0)) {
            rows++;
            if (CGRectGetMaxY(f) > maxY) maxY = CGRectGetMaxY(f);
        }
    }
    if (rows < 4 || maxY < 120) return;
    for (UIView *sub in sv.subviews) {
        if (sub.bounds.size.width <= 12 && [sub isKindOfClass:[UIImageView class]]) continue;
        if (sub.frame.origin.y >= maxY - 4.0) {
            sub.hidden = YES;
            sub.alpha = 0.0;
            sub.userInteractionEnabled = NO;
        } else {
            sub.hidden = NO;
            sub.alpha = 1.0;
            sub.userInteractionEnabled = YES;
        }
    }
    if (sv.contentSize.height > maxY + 32.0) {
        sv.contentSize = CGSizeMake(sv.contentSize.width, maxY + 24.0);
    }
}

static void VKSTCleanMenuIfNeeded(UIViewController *vc) {
    if (!VKSTCleanMenuEnabled() || !vc || !vc.isViewLoaded) return;
    NSString *title = (vc.navigationItem.title.length > 0 ? vc.navigationItem.title : vc.title) ?: @"";
    BOOL headerOK = [title isEqualToString:@"Меню"] || [title isEqualToString:@"Menu"] ||
                    [title isEqualToString:@"Сервисы"] || [title isEqualToString:@"Services"] ||
                    VKSTHasMenuHeader(vc.view, vc.view, 0);
    if (!headerOK) return;

    NSMutableSet *f = [NSMutableSet set];
    VKSTCollectMenuLabels(vc.view, f, 0);
    if (f.count < 4) return;
    VKSTApplyCleanMenu(VKSTFindMenuScrollView(vc.view, 0));
    __weak UIViewController *weakVC = vc;
    for (NSNumber *delay in @[@0.2, @0.6]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakVC && VKSTCleanMenuEnabled()) VKSTApplyCleanMenu(VKSTFindMenuScrollView(weakVC.view, 0));
        });
    }
}

static BOOL VKSTIsDialogScreen(UIViewController *vc) {
    if (!vc || [vc isKindOfClass:[UINavigationController class]] || [vc isKindOfClass:[UITabBarController class]]) return NO;
    NSString *cls = NSStringFromClass(vc.class).lowercaseString;
    BOOL nameMatch = ([cls containsString:@"dialog"] || [cls containsString:@"conversation"] ||
                      [cls containsString:@"chat"] || [cls containsString:@"history"]);
    if (!nameMatch) return NO;
    static NSArray<NSString *> *sExcluded;
    static dispatch_once_t onceEx;
    dispatch_once(&onceEx, ^{
        sExcluded = @[@"list", @"settings", @"search", @"picker", @"style", @"tab", @"folder",
                      @"preview", @"alert", @"sheet", @"popover", @"call", @"menu", @"profile",
                      @"info", @"reaction", @"attach", @"member", @"create", @"invite"];
    });
    for (NSString *ex in sExcluded) {
        if ([cls containsString:ex]) return NO;
    }
    return (vc.navigationController.viewControllers.count >= 2 || vc.hidesBottomBarWhenPushed);
}

static void VKSTUpdateDialogEyeButton(UIViewController *vc) {
    gLastDialogVC = vc;
    BOOL enabled = VKSTAntiReadEnabled();
    BOOL navBarVisible = (vc.navigationController != nil &&
                          !vc.navigationController.navigationBarHidden &&
                          !vc.navigationController.navigationBar.hidden &&
                          vc.navigationController.navigationBar.alpha > 0.1);

    UIBarButtonItem *navEye = objc_getAssociatedObject(vc, "vkst_dialog_nav_eye");
    UIButton *floatEye = objc_getAssociatedObject(vc, "vkst_dialog_float_eye");

    if (!enabled) {
        if (navEye) {
            NSMutableArray *items = [vc.navigationItem.rightBarButtonItems mutableCopy];
            [items removeObject:navEye];
            vc.navigationItem.rightBarButtonItems = items;
            objc_setAssociatedObject(vc, "vkst_dialog_nav_eye", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (floatEye) floatEye.hidden = YES;
        return;
    }

    if (navBarVisible) {
        if (!navEye) {
            UIBarButtonItem *eye = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"eye"]
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:[VKSTSettingsInjector shared]
                                                                   action:@selector(markDialogReadFromSender:)];
            eye.accessibilityLabel = @"Отметить прочитанным";
            NSMutableArray *items = [vc.navigationItem.rightBarButtonItems mutableCopy] ?: [NSMutableArray array];
            [items insertObject:eye atIndex:0];
            vc.navigationItem.rightBarButtonItems = items;
            objc_setAssociatedObject(vc, "vkst_dialog_nav_eye", eye, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (floatEye) floatEye.hidden = YES;
    } else {
        if (!floatEye) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium];
            [btn setImage:[UIImage systemImageNamed:@"eye" withConfiguration:cfg] forState:UIControlStateNormal];
            btn.tintColor = [UIColor labelColor];
            btn.backgroundColor = [[UIColor secondarySystemBackgroundColor] colorWithAlphaComponent:0.9];
            btn.layer.cornerRadius = 18;
            btn.accessibilityLabel = @"Отметить прочитанным";
            btn.translatesAutoresizingMaskIntoConstraints = NO;
            [btn addTarget:[VKSTSettingsInjector shared]
                    action:@selector(markDialogReadFromSender:)
          forControlEvents:UIControlEventTouchUpInside];
            [vc.view addSubview:btn];
            [NSLayoutConstraint activateConstraints:@[
                [btn.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor constant:6],
                [btn.trailingAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.trailingAnchor constant:-56],
                [btn.widthAnchor constraintEqualToConstant:36],
                [btn.heightAnchor constraintEqualToConstant:36]
            ]];
            objc_setAssociatedObject(vc, "vkst_dialog_float_eye", btn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            floatEye = btn;
        }
        floatEye.hidden = NO;
        [vc.view bringSubviewToFront:floatEye];
    }
}

static void VKSTShowWelcomeOrPostLoginIfNeeded(UIViewController *host) {
    static BOOL showing = NO;
    if (showing || !host || host.presentedViewController) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL welcomeDone = [ud boolForKey:kPrefWelcomeShown];
    BOOL postLoginDone = [ud boolForKey:kPrefPostLoginShown];
    if (welcomeDone && postLoginDone) return;

    if (!welcomeDone) {
        showing = YES;
        [ud setBool:YES forKey:kPrefWelcomeShown];
        [ud synchronize];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"VK Mod v1.1"
                                                                    message:@"Мод для ВКонтакте: невидимка (нечиталка и неписалка), музыка со скачиванием и загрузкой в Яндекс Музыку, настройка вкладок, без рекламы и телеметрии.\n\nАвтор: alexl2004 (github.com/alexl2004games)"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"Продолжить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            showing = NO;
        }]];
        [host presentViewController:ac animated:YES completion:nil];
        return;
    }

    if (!postLoginDone && gOriginalTabKeys.count >= 2) {
        showing = YES;
        [ud setBool:YES forKey:kPrefPostLoginShown];
        [ud synchronize];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Настройки мода"
                                                                    message:@"Настройки мода открываются 5 быстрыми нажатиями на любую вкладку в нижней панели (а также через «Настройки» VK)."
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"Понятно" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            showing = NO;
        }]];
        [host presentViewController:ac animated:YES completion:nil];
    }
}

static void (*gOrigVCViewDidAppear)(id, SEL, BOOL) = NULL;
static void VKST_vcViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    if (gOrigVCViewDidAppear) gOrigVCViewDidAppear(self, _cmd, animated);
    if (!gDidAttachDockRecognizer) VKSTAttachDockTapIfNeeded();
    if (!self.isViewLoaded || self.view.bounds.size.height < 300) return;
    NSString *cls = NSStringFromClass(self.class);
    if ([cls hasPrefix:@"UI"] || [cls hasPrefix:@"_UI"] || [cls hasPrefix:@"VKST"] || [cls hasPrefix:@"VKStealth"]) return;
    VKSTShowWelcomeOrPostLoginIfNeeded(self);
    if (VKSTIsVKSettingsScreen(self)) {
        VKSTInjectIntoSettingsScreen(self);
    } else if (VKSTIsDialogScreen(self)) {
        VKSTUpdateDialogEyeButton(self);
    } else {
        VKSTCleanMenuIfNeeded(self);
    }
}

static void VKSTNoop0(id self, SEL _cmd) {}
static void VKSTNoop1(id self, SEL _cmd, id a) {}
static void VKSTNoop2(id self, SEL _cmd, id a, id b) {}
static BOOL VKSTNo(id self, SEL _cmd) { return NO; }

#pragma mark - Constructor

__attribute__((constructor))
static void VKStealthTweakInit(void) {
    @autoreleasepool {
        // 1. Spoof mainBundle bundleIdentifier back to com.hvosty.app when Sideloadly appends Team ID
        Method mBid = class_getInstanceMethod([NSBundle class], @selector(bundleIdentifier));
        if (mBid) {
            gOrigBundleIdentifier = (NSString *(*)(id, SEL))method_getImplementation(mBid);
            method_setImplementation(mBid, (IMP)VKST_bundleIdentifier);
        }
        Method mInfoKey = class_getInstanceMethod([NSBundle class], @selector(objectForInfoDictionaryKey:));
        if (mInfoKey) {
            gOrigObjectForInfoKey = (id (*)(id, SEL, NSString *))method_getImplementation(mInfoKey);
            method_setImplementation(mInfoKey, (IMP)VKST_objectForInfoDictionaryKey);
        }

        // 2. Hook NSURLSession task creation ONLY for /method/messages.markAsRead & messages.setActivity
        Class sessionCls = [NSURLSession class];
        Method mData = class_getInstanceMethod(sessionCls, @selector(dataTaskWithRequest:));
        if (mData) {
            gOrigDataTaskWithReq = (NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *))method_getImplementation(mData);
            method_setImplementation(mData, (IMP)VKST_dataTaskWithRequest);
        }
        Method mDataComp = class_getInstanceMethod(sessionCls, @selector(dataTaskWithRequest:completionHandler:));
        if (mDataComp) {
            gOrigDataTaskWithReqCompletion = (NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *, void (^)(NSData *, NSURLResponse *, NSError *)))method_getImplementation(mDataComp);
            method_setImplementation(mDataComp, (IMP)VKST_dataTaskWithRequestCompletion);
        }
        Method mUp = class_getInstanceMethod(sessionCls, @selector(uploadTaskWithRequest:fromData:));
        if (mUp) {
            gOrigUploadTaskWithReqData = (NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *))method_getImplementation(mUp);
            method_setImplementation(mUp, (IMP)VKST_uploadTaskWithRequestFromData);
        }
        Method mUpComp = class_getInstanceMethod(sessionCls, @selector(uploadTaskWithRequest:fromData:completionHandler:));
        if (mUpComp) {
            gOrigUploadTaskWithReqDataCompletion = (NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *, void (^)(NSData *, NSURLResponse *, NSError *)))method_getImplementation(mUpComp);
            method_setImplementation(mUpComp, (IMP)VKST_uploadTaskWithRequestFromDataCompletion);
        }

        // 3. Hook VK's modern DSUITabBarConfiguration (JREEFalcon.framework)
        Class dsuiCfg = NSClassFromString(@"DSUITabBarConfiguration");
        if (dsuiCfg) {
            Method mInit = class_getInstanceMethod(dsuiCfg, NSSelectorFromString(@"initWithViewControllers:selectedIndex:"));
            if (mInit) {
                gOrigDSUIInit = (id (*)(id, SEL, NSArray *, NSInteger))method_getImplementation(mInit);
                method_setImplementation(mInit, (IMP)VKST_DSUI_initWithViewControllers);
            }
            Method mSet = class_getInstanceMethod(dsuiCfg, NSSelectorFromString(@"setViewControllers:"));
            if (mSet) {
                gOrigDSUISetVCs = (void (*)(id, SEL, NSArray *))method_getImplementation(mSet);
                method_setImplementation(mSet, (IMP)VKST_DSUI_setViewControllers);
            }
            Method mSetIdx = class_getInstanceMethod(dsuiCfg, NSSelectorFromString(@"setSelectedIndex:"));
            if (mSetIdx) {
                gOrigDSUISetSelectedIndex = (void (*)(id, SEL, NSInteger))method_getImplementation(mSetIdx);
                method_setImplementation(mSetIdx, (IMP)VKST_DSUI_setSelectedIndex);
            }
        }

        // 4. Hook UITabBarController & VATabbarController (tab filtering + startup default tab lock)
        Method mSetVCsAnim = class_getInstanceMethod([UITabBarController class], @selector(setViewControllers:animated:));
        if (mSetVCsAnim) {
            gOrigUITabSetVCsAnim = (void (*)(id, SEL, NSArray *, BOOL))method_getImplementation(mSetVCsAnim);
            method_setImplementation(mSetVCsAnim, (IMP)VKST_UITab_setViewControllersAnimated);
        }
        Method mSetVCs = class_getInstanceMethod([UITabBarController class], @selector(setViewControllers:));
        if (mSetVCs) {
            gOrigUITabSetVCs = (void (*)(id, SEL, NSArray *))method_getImplementation(mSetVCs);
            method_setImplementation(mSetVCs, (IMP)VKST_UITab_setViewControllers);
        }
        Method mUITabSel = class_getInstanceMethod([UITabBarController class], @selector(setSelectedIndex:));
        if (mUITabSel) {
            gOrigUITabSetSelectedIndex = (void (*)(id, SEL, NSUInteger))method_getImplementation(mUITabSel);
            method_setImplementation(mUITabSel, (IMP)VKST_UITab_setSelectedIndex);
        }
        Class vaTabCls = NSClassFromString(@"VATabbarController");
        if (vaTabCls) {
            Method mVASel = class_getInstanceMethod(vaTabCls, @selector(setSelectedIndex:));
            if (mVASel && method_getImplementation(mVASel) != (IMP)VKST_UITab_setSelectedIndex) {
                gOrigVATabSetSelectedIndex = (void (*)(id, SEL, NSUInteger))method_getImplementation(mVASel);
                method_setImplementation(mVASel, (IMP)VKST_VATab_setSelectedIndex);
            }
            Method mVADidSel = class_getInstanceMethod(vaTabCls, NSSelectorFromString(@"tabbar:didSelectItemAtIndex:"));
            if (mVADidSel) {
                gOrigVATabDidSelect = (void (*)(id, SEL, id, NSInteger))method_getImplementation(mVADidSel);
                method_setImplementation(mVADidSel, (IMP)VKST_VATab_didSelectItem);
            }
        }

        // 5. Inject Mod Settings, Dialog Eye Button & Clean Menu
        Method mAppear = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
        if (mAppear) {
            gOrigVCViewDidAppear = (void (*)(id, SEL, BOOL))method_getImplementation(mAppear);
            method_setImplementation(mAppear, (IMP)VKST_vcViewDidAppear);
        }

        // 6. Disable built-in analytics/telemetry SDKs (MyTracker, MyTarget FP, Tracer, VKTelemetry)
        if (VKSTTelemetryBlockEnabled()) {
            Class mr = NSClassFromString(@"MRMyTracker");
            if (mr) {
                for (NSString *s in @[@"flush", @"trackLaunchManually"]) {
                    Method m = class_getClassMethod(mr, NSSelectorFromString(s));
                    if (m) method_setImplementation(m, (IMP)VKSTNoop0);
                }
                for (NSString *s in @[@"setupTracker:", @"trackEventWithName:", @"trackAdEvent:", @"trackMiniAppEvent:"]) {
                    Method m = class_getClassMethod(mr, NSSelectorFromString(s));
                    if (m) method_setImplementation(m, (IMP)VKSTNoop1);
                }
                for (NSString *s in @[@"trackEventWithName:eventParams:", @"trackLoginEvent:withVkConnectId:"]) {
                    Method m = class_getClassMethod(mr, NSSelectorFromString(s));
                    if (m) method_setImplementation(m, (IMP)VKSTNoop2);
                }
            }
            for (NSString *cn in @[@"MTRGFingerprintDataProvider", @"MTRGDeviceDataProvider",
                                   @"MTRGLocationDataProvider", @"MTRGNetworkDataProvider"]) {
                Class c = NSClassFromString(cn);
                if (!c) continue;
                for (NSString *s in @[@"collectData", @"startMonitoring"]) {
                    Method m = class_getInstanceMethod(c, NSSelectorFromString(s));
                    if (m) method_setImplementation(m, (IMP)VKSTNoop0);
                }
            }
            Class tr = NSClassFromString(@"TracerImpl");
            if (tr) {
                Method m1 = class_getInstanceMethod(tr, NSSelectorFromString(@"silentLog:"));
                if (m1) method_setImplementation(m1, (IMP)VKSTNoop1);
                Method m2 = class_getInstanceMethod(tr, NSSelectorFromString(@"sendPerformance:value:"));
                if (m2) method_setImplementation(m2, (IMP)VKSTNoop2);
            }
            Class sp = NSClassFromString(@"VKTelemetrySpan");
            if (sp) {
                Method m = class_getInstanceMethod(sp, NSSelectorFromString(@"isRecording"));
                if (m) method_setImplementation(m, (IMP)VKSTNo);
            }
        }
    }
}
