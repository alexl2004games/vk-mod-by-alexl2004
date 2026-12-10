#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
#import "VKMusicMenu.h"
#import "VKMusicDownloader.h"

static NSString *const kPrefAntiRead        = @"vkst_anti_read_enabled";
static NSString *const kPrefAntiTyping      = @"vkst_anti_typing_enabled";
static NSString *const kPrefAdBlock         = @"vkst_ad_block_enabled";
static NSString *const kPrefTelemetryBlock  = @"vkst_telemetry_block_enabled";
static NSString *const kPrefCleanMenu       = @"vkst_clean_menu_enabled";
static NSString *const kPrefHideRecs        = @"vkst_hide_recs_enabled";
static NSString *const kPrefStripMetadata   = @"vkst_strip_metadata_enabled";
static NSString *const kPrefHiddenTabs      = @"vkst_hidden_tab_keys";
static NSString *const kPrefSelectedTabs    = @"vkst_selected_tab_keys";
static NSString *const kPrefDefaultTab      = @"vkst_default_tab_key";
static NSString *const kPrefBgPlayback       = @"vkst_bg_playback_enabled";
static NSString *const kPrefLiquidGlassDock  = @"vkst_liquid_glass_dock_enabled";
static NSString *const kPrefWelcomeShown     = @"vkst_welcome_shown_v1";
static NSString *const kPrefPostLoginShown   = @"vkst_post_login_hint_v1";
static NSString *const kOriginalBundleID     = @"com.hvosty.app";
static VKSTUnifiedMusicTabController *gUnifiedMusicTab = nil;

static os_unfair_lock gAllowReadLock            = OS_UNFAIR_LOCK_INIT;
static CFAbsoluteTime gAllowReadUntil             = 0;
static volatile NSInteger gBlockedReadCount       = 0;
static volatile NSInteger gBlockedTypingCount     = 0;
static volatile NSInteger gBlockedAdsCount        = 0;
static volatile NSInteger gBlockedTelemetryCount  = 0;
static volatile NSInteger gCleanedResponsesCount  = 0;

static volatile BOOL gCachedAntiRead        = YES;
static volatile BOOL gCachedAntiTyping      = YES;
static volatile BOOL gCachedAdBlock         = YES;
static volatile BOOL gCachedTelBlock        = YES;
static volatile BOOL gCachedCleanMenu       = YES;
static volatile BOOL gCachedHideRecs        = YES;
static volatile BOOL gCachedStripMeta       = YES;
static volatile BOOL gCachedBgPlayback      = YES;
static volatile BOOL gCachedLiquidGlassDock = NO;

static void VKSTLoadCachedPrefsIfNeeded(void) {
    static dispatch_once_t oncePrefs;
    dispatch_once(&oncePrefs, ^{
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        __atomic_store_n(&gCachedAntiRead,        ([ud objectForKey:kPrefAntiRead] == nil)       ? YES : [ud boolForKey:kPrefAntiRead], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedAntiTyping,      ([ud objectForKey:kPrefAntiTyping] == nil)     ? YES : [ud boolForKey:kPrefAntiTyping], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedAdBlock,         ([ud objectForKey:kPrefAdBlock] == nil)        ? YES : [ud boolForKey:kPrefAdBlock], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedTelBlock,        ([ud objectForKey:kPrefTelemetryBlock] == nil) ? YES : [ud boolForKey:kPrefTelemetryBlock], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedCleanMenu,       ([ud objectForKey:kPrefCleanMenu] == nil)      ? YES : [ud boolForKey:kPrefCleanMenu], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedHideRecs,        ([ud objectForKey:kPrefHideRecs] == nil)       ? YES : [ud boolForKey:kPrefHideRecs], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedStripMeta,       ([ud objectForKey:kPrefStripMetadata] == nil)  ? YES : [ud boolForKey:kPrefStripMetadata], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedBgPlayback,      ([ud objectForKey:kPrefBgPlayback] == nil)     ? YES : [ud boolForKey:kPrefBgPlayback], __ATOMIC_RELEASE);
        __atomic_store_n(&gCachedLiquidGlassDock, [ud boolForKey:kPrefLiquidGlassDock], __ATOMIC_RELEASE);
    });
}

static __weak id gTabHostObject             = nil;
static NSInteger gTabHostKind               = 0;
static NSArray<UIViewController *> *gOriginalTabControllers = nil;
static NSArray<NSString *> *gOriginalTabKeys = nil;
static NSArray<NSString *> *gOriginalTabTitles = nil;
static BOOL gDidApplyDefaultTab             = NO;
static NSTimeInterval gStartupEnforceStart  = 0;
static NSTimeInterval gStartupEnforceUntil  = 0;
static __weak id gMainTabController         = nil;
static NSMutableDictionary<NSString *, id> *gStockNewTabItemsByKey = nil;
static NSMutableDictionary<NSString *, NSString *> *gCatalogTitlesByKey = nil;
static NSArray<NSString *> *gStockActiveTabKeys = nil;
static NSArray<NSString *> *gCatalogTabKeys = nil;
static NSArray<NSString *> *gCurrentActiveTabKeys = nil;
static BOOL gApplyingMainItems              = NO;
static Class gStockTabItemClass             = Nil;
static BOOL gStockItemsRequireController    = NO;
static NSTimeInterval gLastDockLongPressTime = 0;
static BOOL gDidAttachDockRecognizer        = NO;
static NSHashTable *gServiceLocators        = nil;
static NSHashTable *gFeedCaches             = nil;
static NSHashTable *gShowcaseColViews       = nil;
static BOOL gDidClearShowcaseCacheOnce      = NO;
static NSDictionary<NSString *, NSValue *> *gOrigProcessContextMap = nil;
static NSDictionary<NSString *, NSValue *> *gOrigNoParamBoolMap    = nil;
static NSDictionary<NSString *, NSValue *> *gOrigVoid0Map          = nil;
static NSDictionary<NSString *, NSValue *> *gOrigVoid1ObjMap       = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigProcessContextMut = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigNoParamBoolMut    = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigVoid0Mut          = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigVoid1ObjMut       = nil;
static os_unfair_lock gTrackedPlayersLock    = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock gVKAPISessionLock      = OS_UNFAIR_LOCK_INIT;
static NSString *gVKAPIHost                  = nil;
static NSString *gVKAPIAccessToken           = nil;
static NSString *gVKAPIAuthHeader            = nil;
static NSString *gVKAPIVersion               = nil;
static NSString *gVKAPILang                  = nil;
static NSString *gVKAPIUserAgent             = nil;
static NSHashTable *gTrackedAVPlayers       = nil;
static NSHashTable *gTrackedAVPlayerLayers  = nil;
static NSHashTable *gTrackedPiPControllers  = nil;
static NSHashTable *gSnapshotBgPlayers      = nil;
static volatile BOOL gAppInBackground       = NO;
static volatile BOOL gAppIsInactive         = NO;
static CFAbsoluteTime gBgProtectUntil       = 0;
static NSDictionary<NSString *, NSValue *> *gBgNoParamBoolMap = nil;
static NSDictionary<NSString *, NSValue *> *gBgSetBoolMap     = nil;
static NSDictionary<NSString *, NSValue *> *gBgVoid0Map       = nil;
static NSDictionary<NSString *, NSValue *> *gBgVoid1ObjMap    = nil;
static NSMutableDictionary<NSString *, NSValue *> *gBgNoParamBoolMut = nil;
static NSMutableDictionary<NSString *, NSValue *> *gBgSetBoolMut     = nil;
static NSMutableDictionary<NSString *, NSValue *> *gBgVoid0Mut       = nil;
static NSMutableDictionary<NSString *, NSValue *> *gBgVoid1ObjMut    = nil;

#pragma mark - Preferences Helpers

static void VKSTLog(NSString *cat, NSString *fmt, ...) {
    if (![VKSTLogger isEnabled]) return;
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    if (msg.length > 0) [VKSTLogger logCategory:cat message:msg];
}

static BOOL VKSTAntiReadEnabled(void)       { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedAntiRead, __ATOMIC_ACQUIRE); }
static BOOL VKSTAntiTypingEnabled(void)     { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedAntiTyping, __ATOMIC_ACQUIRE); }
static BOOL VKSTAdBlockEnabled(void)        { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedAdBlock, __ATOMIC_ACQUIRE); }
static BOOL VKSTTelemetryBlockEnabled(void) { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedTelBlock, __ATOMIC_ACQUIRE); }
static BOOL VKSTCleanMenuEnabled(void)      { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedCleanMenu, __ATOMIC_ACQUIRE); }
static BOOL VKSTHideRecsEnabled(void)       { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedHideRecs, __ATOMIC_ACQUIRE); }
static BOOL VKSTStripMetadataEnabled(void)  { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedStripMeta, __ATOMIC_ACQUIRE); }
static BOOL VKSTBgPlaybackEnabled(void)     { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedBgPlayback, __ATOMIC_ACQUIRE); }
static BOOL VKSTLiquidGlassDockEnabled(void) { VKSTLoadCachedPrefsIfNeeded(); return __atomic_load_n(&gCachedLiquidGlassDock, __ATOMIC_ACQUIRE); }

static BOOL VKSTUnifiedMusicTabEnabled(void) {
    return NO;
}

static NSInteger VKSTUnifiedMusicMode(void) {
    return 0;
}

static BOOL VKSTReplaceMusicTabEnabled(void) {
    return NO;
}

static BOOL VKSTIsMusicKey(NSString *key, NSString *title) {
    NSString *k = key ? key.lowercaseString : @"";
    NSString *t = title ? title.lowercaseString : @"";
    return [k containsString:@"music"] || [k containsString:@"audio"] || [t isEqualToString:@"музыка"] || [t isEqualToString:@"music"];
}

static BOOL VKSTIsMusicTabAtIndex(NSUInteger idx) {
    if (idx >= gOriginalTabKeys.count || idx >= gOriginalTabTitles.count) return NO;
    return VKSTIsMusicKey(gOriginalTabKeys[idx], gOriginalTabTitles[idx]);
}

static UIViewController *VKSTCustomMusicTabControllerForOriginal(UIViewController *origVC) {
    if (!origVC) return origVC;
    if (!VKSTUnifiedMusicTabEnabled()) {
        if (gUnifiedMusicTab && gUnifiedMusicTab.originalMusicController == origVC) {
            [gUnifiedMusicTab detachOriginalMusicController];
        }
        return origVC;
    }
    if ([origVC isKindOfClass:[VKSTUnifiedMusicTabController class]]) {
        return origVC;
    }
    if (!gUnifiedMusicTab) {
        gUnifiedMusicTab = [[VKSTUnifiedMusicTabController alloc] initWithOriginalMusicController:origVC
                                                                                      defaultMode:VKSTUnifiedMusicMode()];
    } else {
        [gUnifiedMusicTab updateOriginalMusicController:origVC];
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
    gUnifiedMusicTab.tabBarItem = item;
    if (gUnifiedMusicTab.musicMenuController) {
        gUnifiedMusicTab.musicMenuController.tabBarItem = item;
    }

    SEL selGetDsui = NSSelectorFromString(@"dsui_tabBarItemConfiguration");
    SEL selSetDsui = NSSelectorFromString(@"setDsui_tabBarItemConfiguration:");
    if ([origVC respondsToSelector:selGetDsui] && [gUnifiedMusicTab respondsToSelector:selSetDsui]) {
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
            ((void (*)(id, SEL, id))objc_msgSend)(gUnifiedMusicTab, selSetDsui, dsuiItem);
        }
    }
    return gUnifiedMusicTab;
}

static NSArray<NSDictionary<NSString *, NSString *> *> *VKSTStaticCatalogSpecs(void) {
    static NSArray<NSDictionary<NSString *, NSString *> *> *specs = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        specs = @[
            @{@"key": @"home",     @"sel": @"home",     @"title": @"Главная"},
            @{@"key": @"messages", @"sel": @"messages", @"title": @"Мессенджер"},
            @{@"key": @"hub",      @"sel": @"hub",      @"title": @"Сервисы"},
            @{@"key": @"friends",  @"sel": @"friends",  @"title": @"Друзья"},
            @{@"key": @"groups",   @"sel": @"groups",   @"title": @"Сообщества"},
            @{@"key": @"music",    @"sel": @"music",    @"title": @"Музыка"},
            @{@"key": @"video",    @"sel": @"video",    @"title": @"Видео"},
            @{@"key": @"clips",    @"sel": @"clips",    @"title": @"Клипы"},
            @{@"key": @"profile",  @"sel": @"profile",  @"title": @"Профиль"},
            @{@"key": @"overview", @"sel": @"overview", @"title": @"Обзор"},
            @{@"key": @"games",    @"sel": @"games",    @"title": @"Игры"},
            @{@"key": @"search",   @"sel": @"search",   @"title": @"Поиск"}
        ];
    });
    return specs;
}

static NSString *VKSTNormalizeTabKey(NSString *raw) {
    if (raw.length == 0) return @"";
    NSString *s = raw.lowercaseString;
    if ([s hasPrefix:@"stat_"]) s = [s substringFromIndex:5];
    if ([s isEqualToString:@"home"] || [s containsString:@"feed"] || [s containsString:@"news"] || [s isEqualToString:@"главная"] || [s isEqualToString:@"новости"]) return @"home";
    if ([s isEqualToString:@"messages"] || [s isEqualToString:@"im"] || [s isEqualToString:@"dialogs"] || [s containsString:@"dialog"] || [s containsString:@"messag"] || [s containsString:@"chat"] || [s isEqualToString:@"мессенджер"] || [s isEqualToString:@"сообщения"]) return @"messages";
    if ([s isEqualToString:@"hub"] || [s isEqualToString:@"menu"] || [s isEqualToString:@"more"] || [s isEqualToString:@"super_app"] || [s containsString:@"superapp"] || [s containsString:@"service"] || [s isEqualToString:@"сервисы"] || [s isEqualToString:@"меню"]) return @"hub";
    if ([s isEqualToString:@"friends"] || [s containsString:@"friend"] || [s isEqualToString:@"друзья"]) return @"friends";
    if ([s isEqualToString:@"groups"] || [s containsString:@"group"] || [s containsString:@"communit"] || [s isEqualToString:@"сообщества"] || [s isEqualToString:@"группы"]) return @"groups";
    if ([s isEqualToString:@"music"] || [s containsString:@"audio"] || [s isEqualToString:@"музыка"]) return @"music";
    if ([s isEqualToString:@"video"] || [s isEqualToString:@"видео"]) return @"video";
    if ([s isEqualToString:@"clips"] || [s containsString:@"clip"] || [s isEqualToString:@"клипы"]) return @"clips";
    if ([s isEqualToString:@"profile"] || [s isEqualToString:@"профиль"]) return @"profile";
    if ([s isEqualToString:@"games"] || [s containsString:@"game"] || [s isEqualToString:@"игры"]) return @"games";
    if ([s isEqualToString:@"search"] || [s containsString:@"search"] || [s isEqualToString:@"поиск"]) return @"search";
    if ([s isEqualToString:@"overview"] || [s containsString:@"feedback"] || [s containsString:@"discover"] || [s isEqualToString:@"обзор"] || [s isEqualToString:@"уведомления"]) return @"overview";
    return raw;
}

static NSArray<NSString *> *VKSTRebuildCatalogTabKeys(void) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *spec in VKSTStaticCatalogSpecs()) {
        [keys addObject:spec[@"key"]];
    }
    for (NSString *sk in gStockActiveTabKeys) {
        if (sk.length > 0 && ![keys containsObject:sk]) {
            [keys addObject:sk];
        }
    }
    gCatalogTabKeys = [keys copy];
    return gCatalogTabKeys;
}

static NSArray<NSString *> *VKSTAllCatalogTabKeys(void) {
    if (gCatalogTabKeys.count > 0) return gCatalogTabKeys;
    return VKSTRebuildCatalogTabKeys();
}

static id VKSTCreateNewTabBarItemForKey(NSString *key) {
    if (key.length == 0) return nil;
    Class cls = NSClassFromString(@"NewTabBarItem");
    if (!cls) return nil;
    for (NSDictionary<NSString *, NSString *> *spec in VKSTStaticCatalogSpecs()) {
        if ([spec[@"key"] isEqualToString:key]) {
            SEL sel = NSSelectorFromString(spec[@"sel"]);
            if ([cls respondsToSelector:sel]) {
                id obj = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
                if (obj) return obj;
            }
            break;
        }
    }
    return nil;
}

static id VKSTCreateClassicTabBarItemForKey(NSString *key) {
    if (key.length == 0) return nil;
    Class cls = NSClassFromString(@"TabBarItem");
    if (!cls) return nil;
    NSString *selName = [key isEqualToString:@"overview"] ? @"feedback" : nil;
    if (!selName) {
        for (NSDictionary<NSString *, NSString *> *spec in VKSTStaticCatalogSpecs()) {
            if ([spec[@"key"] isEqualToString:key]) {
                selName = spec[@"sel"];
                break;
            }
        }
    }
    if (selName.length > 0) {
        SEL sel = NSSelectorFromString(selName);
        if ([cls respondsToSelector:sel]) {
            id obj = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
            if (obj) return obj;
        }
    }
    return nil;
}

static NSString *VKSTKeyForController(UIViewController *vc, NSUInteger idx);

static NSString *VKSTKeyForRawTabModel(id model) {
    if (!model) return @"";
    SEL selType = NSSelectorFromString(@"type");
    if ([model respondsToSelector:selType]) {
        NSInteger t = ((NSInteger (*)(id, SEL))objc_msgSend)(model, selType);
        switch (t) {
            case 0: return @"home";
            case 1: return @"hub";
            case 2: return @"messages";
            case 3: return @"clips";
            case 4: return @"video";
            case 5: return @"friends";
            case 6: return @"groups";
            case 7: return @"music";
            case 8: return @"profile";
            case 10: return @"overview";
            default: break;
        }
    }
    SEL selItemId = NSSelectorFromString(@"itemID");
    if ([model respondsToSelector:selItemId]) {
        id itemId = ((id (*)(id, SEL))objc_msgSend)(model, selItemId);
        if ([itemId isKindOfClass:[NSString class]] && [(NSString *)itemId length] > 0) {
            NSString *norm = VKSTNormalizeTabKey((NSString *)itemId);
            if (norm.length > 0) return norm;
        }
    }
    SEL selId = NSSelectorFromString(@"SKj0qIEQs83ZYz2UsS1pyoeOP1ZKX0pO");
    if ([model respondsToSelector:selId]) {
        id sid = ((id (*)(id, SEL))objc_msgSend)(model, selId);
        if ([sid isKindOfClass:[NSString class]] && [(NSString *)sid length] > 0) {
            NSString *norm = VKSTNormalizeTabKey((NSString *)sid);
            if (norm.length > 0) return norm;
        }
    }
    SEL selTitle = NSSelectorFromString(@"title");
    if ([model respondsToSelector:selTitle]) {
        id st = ((id (*)(id, SEL))objc_msgSend)(model, selTitle);
        if ([st isKindOfClass:[NSString class]] && [(NSString *)st length] > 0) {
            NSString *norm = VKSTNormalizeTabKey((NSString *)st);
            if (norm.length > 0) return norm;
        }
    }
    return @"";
}

static NSString *VKSTKeyForNewTabBarItem(id item) {
    if (!item) return @"";
    SEL selInner = NSSelectorFromString(@"item");
    if ([item respondsToSelector:selInner]) {
        id inner = ((id (*)(id, SEL))objc_msgSend)(item, selInner);
        NSString *innerKey = VKSTKeyForRawTabModel(inner);
        if (innerKey.length > 0) return innerKey;
    }
    NSString *directKey = VKSTKeyForRawTabModel(item);
    if (directKey.length > 0) return directKey;
    SEL selCtrl = NSSelectorFromString(@"controller");
    if ([item respondsToSelector:selCtrl]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(item, selCtrl);
        if ([ctrl isKindOfClass:[UIViewController class]]) {
            NSString *ck = VKSTKeyForController((UIViewController *)ctrl, 0);
            if (ck.length > 0) return ck;
        }
    }
    return @"";
}

static NSSet<NSString *> *VKSTHiddenTabKeys(void) {
    NSArray<NSString *> *arr = [[NSUserDefaults standardUserDefaults] stringArrayForKey:kPrefHiddenTabs];
    return arr ? [NSSet setWithArray:arr] : [NSSet set];
}

static NSArray<NSString *> *VKSTSelectedTabKeys(void) {
    NSArray<NSString *> *saved = [[NSUserDefaults standardUserDefaults] stringArrayForKey:kPrefSelectedTabs];
    NSMutableArray<NSString *> *res = [NSMutableArray array];
    NSArray<NSString *> *fallbackPool = (gStockActiveTabKeys.count >= 2) ? gStockActiveTabKeys : @[@"home", @"messages", @"hub", @"video", @"clips"];
    if (saved != nil) {
        for (NSString *raw in saved) {
            NSString *nk = VKSTNormalizeTabKey(raw);
            if (nk.length > 0 && ![res containsObject:nk]) {
                [res addObject:nk];
                if (res.count >= 6) break;
            }
        }
    } else {
        NSSet<NSString *> *legacyRawHidden = VKSTHiddenTabKeys();
        NSMutableSet<NSString *> *legacyHidden = [NSMutableSet set];
        for (NSString *hk in legacyRawHidden) {
            NSString *nk = VKSTNormalizeTabKey(hk);
            if (nk.length > 0) [legacyHidden addObject:nk];
        }
        for (NSString *bk in fallbackPool) {
            NSString *nk = VKSTNormalizeTabKey(bk);
            if (nk.length > 0 && ![legacyHidden containsObject:nk] && ![res containsObject:nk]) {
                [res addObject:nk];
                if (res.count >= 6) break;
            }
        }
    }
    if (res.count < 2) {
        for (NSString *bk in fallbackPool) {
            NSString *nk = VKSTNormalizeTabKey(bk);
            if (nk.length > 0 && ![res containsObject:nk]) {
                [res addObject:nk];
                if (res.count >= 2) break;
            }
        }
    }
    if (res.count < 2) {
        for (NSString *ck in VKSTAllCatalogTabKeys()) {
            if (![res containsObject:ck]) {
                [res addObject:ck];
                if (res.count >= 2) break;
            }
        }
    }
    return [res copy];
}

static BOOL VKSTSetTabKeyEnabled(NSString *key, BOOL enabled) {
    NSString *nk = VKSTNormalizeTabKey(key);
    if (nk.length == 0) return NO;
    NSMutableArray<NSString *> *cur = [VKSTSelectedTabKeys() mutableCopy];
    BOOL already = [cur containsObject:nk];
    if (enabled) {
        if (!already) {
            if (cur.count >= 6) return NO;
            [cur addObject:nk];
        }
    } else {
        if (already) {
            if (cur.count <= 2) return NO;
            [cur removeObject:nk];
        }
    }
    [[NSUserDefaults standardUserDefaults] setObject:[cur copy] forKey:kPrefSelectedTabs];
    return YES;
}

static void VKSTMoveSelectedTabKey(NSUInteger fromIdx, NSUInteger toIdx) {
    NSMutableArray<NSString *> *cur = [VKSTSelectedTabKeys() mutableCopy];
    if (fromIdx >= cur.count || toIdx >= cur.count || fromIdx == toIdx) return;
    NSString *moving = cur[fromIdx];
    [cur removeObjectAtIndex:fromIdx];
    [cur insertObject:moving atIndex:toIdx];
    [[NSUserDefaults standardUserDefaults] setObject:[cur copy] forKey:kPrefSelectedTabs];
}

static NSArray<NSString *> *VKSTOrderedDockDisplayKeys(void) {
    NSArray<NSString *> *selected = VKSTSelectedTabKeys();
    NSMutableArray<NSString *> *ordered = [NSMutableArray arrayWithArray:selected];
    for (NSString *key in VKSTAllCatalogTabKeys()) {
        if (key.length > 0 && ![ordered containsObject:key]) {
            [ordered addObject:key];
        }
    }
    return [ordered copy];
}

static NSString *VKSTDefaultTabKey(void) {
    return VKSTNormalizeTabKey([[NSUserDefaults standardUserDefaults] stringForKey:kPrefDefaultTab] ?: @"");
}

static void VKSTSetDefaultTabKey(NSString *key) {
    NSString *nk = VKSTNormalizeTabKey(key ?: @"");
    [[NSUserDefaults standardUserDefaults] setObject:nk forKey:kPrefDefaultTab];
}

static NSString *VKSTFriendlyNameForStatName(NSString *stat) {
    if (stat.length == 0) return nil;
    NSString *s = stat.lowercaseString;
    if ([s containsString:@"feed"] || [s containsString:@"news"] || [s isEqualToString:@"home"]) return @"Главная";
    if ([s containsString:@"im"] || [s containsString:@"messag"] || [s containsString:@"chat"] || [s containsString:@"dialog"]) return @"Мессенджер";
    if ([s containsString:@"hub"] || [s containsString:@"service"] || [s containsString:@"superapp"]) return @"Сервисы";
    if ([s containsString:@"clip"]) return @"Клипы";
    if ([s containsString:@"video"]) return @"Видео";
    if ([s containsString:@"music"] || [s containsString:@"audio"]) return @"Музыка";
    if ([s containsString:@"profile"]) return @"Профиль";
    if ([s containsString:@"friend"]) return @"Друзья";
    if ([s containsString:@"group"] || [s containsString:@"communit"]) return @"Сообщества";
    if ([s containsString:@"menu"] || [s containsString:@"more"]) return @"Меню";
    if ([s containsString:@"search"] || [s isEqualToString:@"поиск"]) return @"Поиск";
    if ([s containsString:@"overview"] || [s containsString:@"feedback"] || [s containsString:@"discover"]) return @"Обзор";
    if ([s containsString:@"call"]) return @"Звонки";
    if ([s containsString:@"market"] || [s containsString:@"shop"]) return @"Маркет";
    if ([s containsString:@"game"]) return @"Игры";
    if ([s containsString:@"notif"]) return @"Уведомления";
    return nil;
}

static NSString *VKSTTitleForTabKey(NSString *key) {
    if (key.length == 0) return @"";
    NSString *nk = VKSTNormalizeTabKey(key);
    for (NSDictionary<NSString *, NSString *> *spec in VKSTStaticCatalogSpecs()) {
        if ([spec[@"key"] isEqualToString:nk]) return spec[@"title"];
    }
    NSString *friendly = VKSTFriendlyNameForStatName(nk);
    if (friendly.length > 0) return friendly;
    if (gCatalogTitlesByKey && gCatalogTitlesByKey[key].length > 0) {
        NSString *cachedTitle = gCatalogTitlesByKey[key];
        NSString *mapped = VKSTFriendlyNameForStatName(cachedTitle);
        return mapped.length > 0 ? mapped : cachedTitle;
    }
    return key;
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
    if (stat.length > 0) {
        NSString *norm = VKSTNormalizeTabKey(stat);
        return norm.length > 0 ? norm : [NSString stringWithFormat:@"stat_%@", stat];
    }
    NSString *aid = vc.tabBarItem.accessibilityIdentifier;
    if (aid.length > 0) {
        NSString *norm = VKSTNormalizeTabKey(aid);
        return norm.length > 0 ? norm : aid;
    }
    NSString *title = VKSTTitleForController(vc, idx);
    NSString *normTitle = VKSTNormalizeTabKey(title);
    if (normTitle.length > 0 && ![normTitle isEqualToString:title]) return normTitle;
    return [NSString stringWithFormat:@"tab_%lu_%@", (unsigned long)idx, title];
}

#pragma mark - Request Inspection (Strict /method/ Only — Never Touches Auth/Login)

static BOOL VKSTIsASCIIIdentChar(unichar c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

static BOOL VKSTStringContainsToken(NSString *haystack, NSString *needle) {
    if (haystack.length < needle.length) return NO;
    NSRange searchRange = NSMakeRange(0, haystack.length);
    while (searchRange.length >= needle.length) {
        NSRange r = [haystack rangeOfString:needle options:NSCaseInsensitiveSearch range:searchRange];
        if (r.location == NSNotFound) return NO;
        BOOL leftOK = (r.location == 0) || !VKSTIsASCIIIdentChar([haystack characterAtIndex:r.location - 1]);
        NSUInteger endIdx = NSMaxRange(r);
        BOOL rightOK = (endIdx >= haystack.length) || !VKSTIsASCIIIdentChar([haystack characterAtIndex:endIdx]);
        if (leftOK && rightOK) return YES;
        NSUInteger nextStart = r.location + 1;
        if (nextStart >= haystack.length) break;
        searchRange = NSMakeRange(nextStart, haystack.length - nextStart);
    }
    return NO;
}

static BOOL VKSTDataContainsMethod(NSData *body, NSString *methodName) {
    if (body.length == 0 || body.length > 131072 || methodName.length == 0) return NO;
    NSString *bodyStr = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    if (bodyStr.length == 0) return NO;
    if (VKSTStringContainsToken(bodyStr, methodName)) return YES;
    if ([bodyStr rangeOfString:@"%"].location != NSNotFound) {
        NSString *decoded = [bodyStr stringByRemovingPercentEncoding];
        if (decoded.length > 0 && VKSTStringContainsToken(decoded, methodName)) return YES;
    }
    return NO;
}

static BOOL VKSTQueryContainsMethod(NSURL *url, NSString *methodName) {
    NSString *q = url.query;
    if (q.length == 0 || methodName.length == 0) return NO;
    if (VKSTStringContainsToken(q, methodName)) return YES;
    if ([q rangeOfString:@"%"].location != NSNotFound) {
        NSString *decoded = [q stringByRemovingPercentEncoding];
        if (decoded.length > 0 && VKSTStringContainsToken(decoded, methodName)) return YES;
    }
    return NO;
}

static BOOL VKSTHostMatches(NSString *host, NSArray<NSString *> *domains) {
    NSUInteger hLen = host.length;
    if (hLen == 0) return NO;
    for (NSString *d in domains) {
        NSUInteger dLen = d.length;
        if (hLen == dLen) {
            if ([host isEqualToString:d]) return YES;
        } else if (hLen > dLen + 1) {
            if ([host characterAtIndex:hLen - dLen - 1] == '.' && [host hasSuffix:d]) return YES;
        }
    }
    return NO;
}

static BOOL VKSTIsVKMainHost(NSString *host) {
    static NSArray<NSString *> *sVKDomains;
    static dispatch_once_t onceVK;
    dispatch_once(&onceVK, ^{
        sVKDomains = @[@"vk.com", @"vk.ru", @"vk.me"];
    });
    return VKSTHostMatches(host, sVKDomains);
}

static BOOL VKSTIsAuthURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString ?: @"";
    if (scheme.length > 0 && ![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return NO;
    NSString *h = url.host.lowercaseString ?: @"";
    NSString *p = url.path.lowercaseString ?: @"";
    return [h hasPrefix:@"id.vk."] || [h hasPrefix:@"oauth.vk."] || [h hasPrefix:@"login.vk."] ||
           [h hasPrefix:@"connect.vk."] || [h hasPrefix:@"pass.vk."] || [h hasPrefix:@"auth.vk."] ||
           [h hasPrefix:@"restore.vk."] || [h hasPrefix:@"security.vk."] ||
           [h containsString:@"captcha"] || [p containsString:@"/method/auth."] ||
           [p containsString:@"/method/oauth."] || [p containsString:@"/method/captcha."] ||
           [p containsString:@"/method/account.validate"] || [p containsString:@"/method/account.check"] ||
           [p hasPrefix:@"/oauth/"] || [p hasPrefix:@"/login"] || [p hasPrefix:@"/auth"] ||
           [p hasPrefix:@"/restore"] || [p hasPrefix:@"/security"];
}

static NSString *VKSTExtractMethod(NSURL *url) {
    NSString *p = url.path ?: @"";
    NSRange r = [p rangeOfString:@"/method/" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) return nil;
    NSString *m = [p substringFromIndex:NSMaxRange(r)];
    NSRange sl = [m rangeOfString:@"/"];
    return (sl.location != NSNotFound ? [m substringToIndex:sl.location] : m).lowercaseString;
}

static NSString *VKSTDecodeFormValue(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) return nil;
    NSString *plusFixed = [raw stringByReplacingOccurrencesOfString:@"+" withString:@" "];
    return [plusFixed stringByRemovingPercentEncoding] ?: plusFixed;
}

static void VKSTExtractFormFieldsFromData(NSData *data, NSString **outToken, NSString **outVersion, NSString **outLang) {
    if (![data isKindOfClass:[NSData class]] || data.length < 4 || data.length > 65536) return;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    if (bytes[0] == '{' || bytes[0] == '[' || bytes[0] == '-' || bytes[0] < 0x20 || bytes[0] > 0x7e) return;
    NSString *bodyStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (bodyStr.length == 0 || ![bodyStr containsString:@"="]) return;
    for (NSString *pair in [bodyStr componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = VKSTDecodeFormValue([pair substringToIndex:eq.location]).lowercaseString;
        NSString *v = VKSTDecodeFormValue([pair substringFromIndex:(eq.location + 1)]);
        if (k.length == 0 || v.length == 0) continue;
        if ([k isEqualToString:@"access_token"] && outToken && !*outToken) *outToken = v;
        else if ([k isEqualToString:@"v"] && outVersion && !*outVersion) *outVersion = v;
        else if ([k isEqualToString:@"lang"] && outLang && !*outLang) *outLang = v;
    }
}

void VKSTClearVKAPISessionParams(void) {
    os_unfair_lock_lock(&gVKAPISessionLock);
    gVKAPIHost = nil;
    gVKAPIAccessToken = nil;
    gVKAPIAuthHeader = nil;
    gVKAPIVersion = nil;
    gVKAPILang = nil;
    gVKAPIUserAgent = nil;
    os_unfair_lock_unlock(&gVKAPISessionLock);
}

static void VKSTCaptureVKAPISessionFromRequest(NSURLRequest *req) {
    if (!req || !req.URL) return;
    if ([NSURLProtocol propertyForKey:@"vkst_internal_music" inRequest:req] != nil) return;
    NSString *host = req.URL.host.lowercaseString ?: @"";
    if (!([host isEqualToString:@"api.vk.com"] || [host isEqualToString:@"api.vk.ru"] ||
          [host hasSuffix:@".vk.com"] || [host hasSuffix:@".vk.ru"])) return;
    NSString *path = req.URL.path.lowercaseString ?: @"";
    if (![path containsString:@"/method/"]) return;
    NSString *method = VKSTExtractMethod(req.URL) ?: @"";
    if (method.length == 0) return;
    if ([method hasPrefix:@"auth."] || [method isEqualToString:@"account.unregisterdevice"] || [method containsString:@"logout"]) {
        VKSTClearVKAPISessionParams();
        return;
    }

    NSDictionary<NSString *, NSString *> *headers = req.allHTTPHeaderFields;
    NSString *ua = headers[@"User-Agent"] ?: headers[@"user-agent"];
    NSString *authHdr = headers[@"Authorization"] ?: headers[@"authorization"];
    NSString *token = nil;
    NSString *ver = nil;
    NSString *lang = nil;

    NSURLComponents *comp = [NSURLComponents componentsWithURL:req.URL resolvingAgainstBaseURL:NO];
    for (NSURLQueryItem *qi in comp.queryItems) {
        NSString *k = qi.name.lowercaseString ?: @"";
        NSString *v = qi.value;
        if (v.length == 0) continue;
        if ([k isEqualToString:@"access_token"] && !token) token = v;
        else if ([k isEqualToString:@"v"] && !ver) ver = v;
        else if ([k isEqualToString:@"lang"] && !lang) lang = v;
    }

    if ((!token || !ver || !lang) && req.HTTPBody.length > 0) {
        NSString *ct = (headers[@"Content-Type"] ?: headers[@"content-type"] ?: @"").lowercaseString;
        if (ct.length == 0 || [ct containsString:@"application/x-www-form-urlencoded"] || [ct containsString:@"text/plain"]) {
            VKSTExtractFormFieldsFromData(req.HTTPBody, &token, &ver, &lang);
        }
    }

    if (token.length < 20 && authHdr.length < 20) return;

    os_unfair_lock_lock(&gVKAPISessionLock);
    if (host.length > 0) gVKAPIHost = [host copy];
    if (token.length >= 20) gVKAPIAccessToken = [token copy];
    if (authHdr.length >= 20) gVKAPIAuthHeader = [authHdr copy];
    if (ver.length > 0) gVKAPIVersion = [ver copy];
    if (lang.length > 0) gVKAPILang = [lang copy];
    if (ua.length > 0) gVKAPIUserAgent = [ua copy];
    os_unfair_lock_unlock(&gVKAPISessionLock);
}

NSDictionary<NSString *, NSString *> *VKSTCopyVKAPISessionParams(void) {
    os_unfair_lock_lock(&gVKAPISessionLock);
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionaryWithCapacity:6];
    if (gVKAPIHost.length > 0) out[@"host"] = gVKAPIHost;
    if (gVKAPIAccessToken.length > 0) out[@"token"] = gVKAPIAccessToken;
    if (gVKAPIAuthHeader.length > 0) out[@"auth"] = gVKAPIAuthHeader;
    if (gVKAPIVersion.length > 0) out[@"v"] = gVKAPIVersion;
    if (gVKAPILang.length > 0) out[@"lang"] = gVKAPILang;
    if (gVKAPIUserAgent.length > 0) out[@"ua"] = gVKAPIUserAgent;
    os_unfair_lock_unlock(&gVKAPISessionLock);
    return [out copy];
}

static BOOL VKSTIsAllowReadWindowActive(void) {
    os_unfair_lock_lock(&gAllowReadLock);
    CFAbsoluteTime until = gAllowReadUntil;
    os_unfair_lock_unlock(&gAllowReadLock);
    return CFAbsoluteTimeGetCurrent() <= until;
}

static void VKSTSetAllowReadWindow(NSTimeInterval seconds) {
    os_unfair_lock_lock(&gAllowReadLock);
    gAllowReadUntil = CFAbsoluteTimeGetCurrent() + seconds;
    os_unfair_lock_unlock(&gAllowReadLock);
}

static BOOL VKSTShouldBlockRequest(NSURLRequest *request, NSData *extraBody, BOOL *isReadOut, BOOL *isTypingOut, BOOL *isEmptyListOut) {
    if (isReadOut) *isReadOut = NO;
    if (isTypingOut) *isTypingOut = NO;
    if (isEmptyListOut) *isEmptyListOut = NO;
    NSURL *url = request.URL;
    if (!url || VKSTIsAuthURL(url)) return NO;
    NSString *scheme = url.scheme.lowercaseString ?: @"";
    if (scheme.length > 0 && ![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return NO;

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
            VKSTLog(@"NET", @"block tel host=%@", host);
            return YES;
        }
    }

    if (VKSTAdBlockEnabled()) {
        static NSArray<NSString *> *sAdHosts;
        static NSArray<NSString *> *sYandexDomains;
        static NSArray<NSString *> *sMyDomains;
        static dispatch_once_t onceA;
        dispatch_once(&onceA, ^{
            sAdHosts = @[
                @"ad.mail.ru", @"ads.vk.com", @"ads.vk.ru", @"ad.vk.ru", @"ad.vk.com",
                @"ads.vk.me", @"target.vk.ru", @"target.vk.com", @"r.my.com", @"target.my.com",
                @"rs.mail.ru", @"r.mail.ru", @"rb.mail.ru", @"ad.my.com", @"ads.my.com", @"adx.my.com",
                @"ads.vk-portal.net", @"target.vk-portal.net", @"ad.adriver.ru", @"an.yandex.ru",
                @"adfox.ru", @"yandexadexchange.net", @"yandex.st", @"yandex-net.ru",
                @"admetrica.ru", @"doubleclick.net", @"googlesyndication.com", @"applovin.com",
                @"applvn.com", @"r.vk.ru", @"r.vk.com", @"ssp-rtb.sape.ru"
            ];
            sYandexDomains = @[@"yandex.ru", @"yandex.net", @"yandex.com", @"yandex.com.tr", @"yandex.by", @"yandex.kz"];
            sMyDomains = @[@"my.com"];
        });
        if (VKSTHostMatches(host, sAdHosts) ||
            (VKSTIsVKMainHost(host) &&
             ([path containsString:@"/ads_pixel"] || [path containsString:@"/ads/"] || [abs containsString:@"ad_events="])) ||
            (VKSTHostMatches(host, sYandexDomains) && ([path hasPrefix:@"/ads"] || [path hasPrefix:@"/an/"])) ||
            (VKSTHostMatches(host, sMyDomains) && ([path hasPrefix:@"/ads"] || [path hasPrefix:@"/mobile/"]))) {
            __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
            VKSTLog(@"NET", @"block ad host=%@ path=%@", host, path);
            return YES;
        }
    }

    if (!VKSTIsVKMainHost(host)) return NO;
    NSString *method = VKSTExtractMethod(url);
    if (method.length == 0) return NO;

    BOOL isExecute = [method hasPrefix:@"execute"];
    NSData *body = isExecute ? (extraBody ?: request.HTTPBody) : nil;

    if (VKSTAntiReadEnabled() && !VKSTIsAllowReadWindowActive() &&
        ([method isEqualToString:@"messages.markasread"] ||
         [method isEqualToString:@"channels.markasread"] ||
         [method isEqualToString:@"messages.markconversationsasread"] ||
         [method isEqualToString:@"messages.markreactionsasread"] ||
         (isExecute && (VKSTDataContainsMethod(body, @"messages.markAsRead") ||
                        VKSTQueryContainsMethod(url, @"messages.markAsRead") ||
                        VKSTDataContainsMethod(body, @"channels.markAsRead") ||
                        VKSTQueryContainsMethod(url, @"channels.markAsRead") ||
                        VKSTDataContainsMethod(body, @"messages.markConversationsAsRead") ||
                        VKSTQueryContainsMethod(url, @"messages.markConversationsAsRead") ||
                        VKSTDataContainsMethod(body, @"messages.markReactionsAsRead") ||
                        VKSTQueryContainsMethod(url, @"messages.markReactionsAsRead"))))) {
        if (isReadOut) *isReadOut = YES;
        VKSTLog(@"NET", @"block anti-read method=%@", method);
        return YES;
    }
    if (VKSTAntiTypingEnabled() &&
        ([method isEqualToString:@"messages.setactivity"] ||
         (isExecute && (VKSTDataContainsMethod(body, @"messages.setActivity") || VKSTQueryContainsMethod(url, @"messages.setActivity"))))) {
        if (isTypingOut) *isTypingOut = YES;
        VKSTLog(@"NET", @"block anti-typing method=%@", method);
        return YES;
    }
    if (VKSTAdBlockEnabled() &&
        ([method hasSuffix:@".getads"] || [method isEqualToString:@"shortvideo.getads"] ||
         [method isEqualToString:@"clips.getads"] || [method isEqualToString:@"video.getads"])) {
        if (isEmptyListOut) *isEmptyListOut = YES;
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        VKSTLog(@"NET", @"block ad method=%@", method);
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
                VKSTLog(@"NET", @"block tel method=%@", method);
                return YES;
            }
        }
    }

    if (VKSTAdBlockEnabled()) {
        static NSSet<NSString *> *sAdMethods;
        static dispatch_once_t onceAM;
        dispatch_once(&onceAM, ^{
            sAdMethods = [NSSet setWithArray:@[
                @"account.getbanners", @"audio.getadparams", @"audio.getaudioad", @"video.getads",
                @"stories.getads", @"newsfeed.getads", @"clips.getads", @"shortvideo.getads",
                @"apps.getcatalogbanners", @"apps.getbanner", @"catalog.getbanners",
                @"superapp.getbanners", @"superapp.getpromobanners",
                @"stickers.getpromotion", @"store.getpromotion"
            ]];
        });
        if ([method hasPrefix:@"ads."] || [method hasPrefix:@"adsint."] || [sAdMethods containsObject:method]) {
            __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
            if ([method containsString:@"banners"] && isEmptyListOut) *isEmptyListOut = YES;
            VKSTLog(@"NET", @"block ad method=%@", method);
            return YES;
        }
    }

    if (VKSTCleanMenuEnabled()) {
        static NSSet<NSString *> *sMenuMethods;
        static dispatch_once_t onceMM;
        dispatch_once(&onceMM, ^{
            sMenuMethods = [NSSet setWithArray:@[
                @"superapp.getwidgets", @"superapp.getminiwidgets", @"superapp.getuniversalwidgets",
                @"superapp.getrecommendedapps", @"superapp.getrecs",
                @"superapp.getexplorewidgets", @"superapp.getexplore",
                @"superapp.getfeed", @"widgets.getsuperappwidgets", @"apps.getcatalog",
                @"apps.getrecommendations", @"catalog.getsuperapp"
            ]];
        });
        if ([sMenuMethods containsObject:method]) {
            __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
            if (isEmptyListOut) *isEmptyListOut = YES;
            VKSTLog(@"MENU", @"block method=%@", method);
            return YES;
        }
    }

    return NO;
}

static BOOL VKSTShouldFilterResponseURL(NSURL *url) {
    if (!url || VKSTIsAuthURL(url)) return NO;
    if (!VKSTAdBlockEnabled() && !VKSTTelemetryBlockEnabled() && !VKSTCleanMenuEnabled() && !VKSTHideRecsEnabled()) return NO;
    NSString *host = url.host.lowercaseString ?: @"";
    if (!VKSTIsVKMainHost(host)) return NO;
    NSString *method = VKSTExtractMethod(url);
    if (method.length == 0) {
        return NO;
    }
    if ([method hasPrefix:@"messages."]) return NO;
    static NSArray<NSString *> *sFilterPrefixes;
    static dispatch_once_t onceFP;
    dispatch_once(&onceFP, ^{
        sFilterPrefixes = @[
            @"newsfeed.", @"wall.", @"stories.", @"video.", @"clips.", @"shortvideo.", @"audio.",
            @"account.", @"superapp.", @"menu.", @"execute", @"catalog.", @"discover.", @"market.",
            @"apps.", @"stickers.", @"store.", @"fave.", @"groups.", @"friends."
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

static NSString *VKSTExtractBlockTitle(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    id titleObj = d[@"title"];
    if ([titleObj isKindOfClass:[NSDictionary class]]) titleObj = ((NSDictionary *)titleObj)[@"text"];
    if (![titleObj isKindOfClass:[NSString class]] && [d[@"header"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *hdr = (NSDictionary *)d[@"header"];
        titleObj = hdr[@"title"] ?: hdr[@"text"];
        if ([titleObj isKindOfClass:[NSDictionary class]]) titleObj = ((NSDictionary *)titleObj)[@"text"];
    }
    return [titleObj isKindOfClass:[NSString class]] ? (NSString *)titleObj : nil;
}

static BOOL VKSTIsAdDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    if (VKSTIsTruthy(d[@"marked_as_ads"]) || VKSTIsTruthy(d[@"marked_as_ad"]) ||
        VKSTIsTruthy(d[@"is_ad"]) || VKSTIsTruthy(d[@"is_ads"]) ||
        VKSTIsTruthy(d[@"is_advertisement"]) || VKSTIsTruthy(d[@"is_advertising"]) ||
        VKSTIsTruthy(d[@"is_promo"])) return YES;
    id tObj = d[@"type"];
    NSString *t = [tObj isKindOfClass:[NSString class]] ? [(NSString *)tObj lowercaseString] : @"";
    if (t.length > 0) {
        static NSSet<NSString *> *sAdTypes;
        static dispatch_once_t onceAT;
        dispatch_once(&onceAT, ^{
            sAdTypes = [NSSet setWithArray:@[
                @"ads", @"ad", @"ads_block", @"feed_ads", @"feed_ad", @"story_ad", @"stories_ad", @"ads_story",
                @"story_ads", @"stories_ads", @"promo_stories", @"promo_story", @"video_ad", @"clip_ad",
                @"clip_video_ad", @"short_video_ad", @"ad_clip", @"ads_clip", @"audio_ad", @"clips_ad",
                @"market_ad", @"promo_post", @"ads_post", @"adspost", @"ads_post_snippet_video",
                @"adspostsnippetvideo", @"ads_app_slider", @"adsappslider", @"ads_site", @"adssite",
                @"ads_applovin", @"adsapplovin", @"ads_app", @"adsapp", @"ads_site_slider", @"adssiteslider",
                @"ads_site_slider_special", @"adssitesliderspecial", @"ads_app_video", @"adsappvideo",
                @"ads_post_pretty_cards", @"adspostprettycards", @"ads_yandex", @"adsyandex",
                @"native_ad", @"promoted_post", @"promo_banner", @"info_banner", @"ad_banner",
                @"superapp_banner", @"banner_widget", @"promo_widget", @"ad_widget", @"ads_widget",
                @"advertising", @"promo_card", @"ad_card",
                @"fullscreen_banner", @"stickers_promotion", @"promo_button", @"promobutton",
                @"app_widget", @"appwidget", @"vk_pay_banner", @"vk_combo_banner",
                @"subscription_banner", @"recommended_app", @"recommended_mini_app"
            ]];
        });
        if ([sAdTypes containsObject:t]) return YES;
    }
    if (d[@"ads_id1"] || d[@"ads_id2"] || VKSTIsTruthy(d[@"try_yandex"]) || VKSTIsTruthy(d[@"try_applovin"])) return YES;
    static NSArray<NSString *> *sAdMarkers;
    static NSArray<NSString *> *sAdFlagKeys;
    static NSArray<NSString *> *sAdNestedBoolKeys;
    static NSArray<NSString *> *sAdTypes;
    static NSArray<NSString *> *sWrapKeys;
    static dispatch_once_t onceMk;
    dispatch_once(&onceMk, ^{
        sAdMarkers = @[
            @"ad_data", @"ad_data_impression", @"advertiser_info_url", @"advertiser_info",
            @"advertising_label", @"ad_marker", @"ad_choice", @"ad_info", @"erid",
            @"post_ads_info", @"author_ad", @"ad_source", @"promo_data", @"promo_banner",
            @"ad_banner", @"clips_ads_features", @"ads_features", @"companion_banner",
            @"yandex_ad_info", @"yandex_ad", @"clips_yandex_ad_params", @"feed_yandex_ad",
            @"ad_params", @"ord_info", @"ordInfo", @"clip_ad", @"wb_ad_items",
            @"ads_flags", @"ads_light_pixel_params", @"ad_events", @"ads_stat"
        ];
        sAdFlagKeys = @[
            @"is_clip_ad", @"is_ads_clip", @"is_promo", @"is_promoted", @"is_promo_clip", @"is_ad_clip"
        ];
        sAdNestedBoolKeys = @[
            @"is_ad", @"is_ads", @"is_advertisement", @"marked_as_ads",
            @"is_clip_ad", @"is_ads_clip", @"is_promo", @"is_promoted", @"is_promo_clip", @"is_ad_clip"
        ];
        sAdTypes = @[
            @"ad", @"ads", @"clip_ad", @"promo", @"promo_clip",
            @"yandex_ad", @"sdk_ad", @"sdk_promo_clip", @"advertisement", @"ad_block", @"clips_ads"
        ];
        sWrapKeys = @[@"video", @"clip", @"short_video", @"item"];
    });
    BOOL (^isFlagTrue)(id) = ^BOOL(id val) {
        if ([val isKindOfClass:[NSNumber class]]) return [(NSNumber *)val boolValue];
        if ([val isKindOfClass:[NSString class]]) {
            NSString *s = [(NSString *)val lowercaseString];
            return [s isEqualToString:@"1"] || [s isEqualToString:@"true"];
        }
        return NO;
    };
    BOOL (^hasMarkers)(NSDictionary *) = ^BOOL(NSDictionary *dict) {
        if (![dict isKindOfClass:[NSDictionary class]]) return NO;
        for (NSString *k in sAdMarkers) {
            id v = dict[k];
            if (([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) ||
                ([v isKindOfClass:[NSDictionary class]] && [(NSDictionary *)v count] > 0) ||
                ([v isKindOfClass:[NSArray class]] && [(NSArray *)v count] > 0)) return YES;
        }
        for (NSString *ak in @[@"ads", @"ad"]) {
            id av = dict[ak];
            if (([av isKindOfClass:[NSDictionary class]] && [(NSDictionary *)av count] > 0) ||
                ([av isKindOfClass:[NSArray class]] && [(NSArray *)av count] > 0) ||
                ([av isKindOfClass:[NSNumber class]] && [(NSNumber *)av boolValue])) return YES;
        }
        return NO;
    };
    if (hasMarkers(d)) return YES;
    for (NSString *fk in sAdFlagKeys) {
        if (isFlagTrue(d[fk])) return YES;
    }
    id typeObj = d[@"type"];
    if ([typeObj isKindOfClass:[NSString class]] && [sAdTypes containsObject:[(NSString *)typeObj lowercaseString]]) {
        return YES;
    }
    for (NSString *wk in sWrapKeys) {
        id subObj = d[wk];
        if (![subObj isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *sub = (NSDictionary *)subObj;
        if (hasMarkers(sub)) return YES;
        for (NSString *nk in sAdNestedBoolKeys) {
            if (isFlagTrue(sub[nk])) return YES;
        }
        id st = sub[@"type"];
        if ([st isKindOfClass:[NSString class]] && [sAdTypes containsObject:[(NSString *)st lowercaseString]]) {
            return YES;
        }
    }
    BOOL isPostOrMsg = ([t isEqualToString:@"post"] || d[@"post_id"] != nil || d[@"peer_id"] != nil || d[@"conversation_message_id"] != nil);
    if (!isPostOrMsg) {
        for (NSString *tk in @[@"subtitle", @"description", @"disclaimer", @"legal", @"footer"]) {
            id sv = d[tk];
            if ([sv isKindOfClass:[NSString class]]) {
                NSString *sl = [(NSString *)sv lowercaseString];
                if (sl.length < 300 && ([sl containsString:@"erid:"] || [sl containsString:@"erid "])) return YES;
            }
        }
    }
    return NO;
}

static BOOL VKSTIsRegularVideoDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    if (VKSTIsTruthy(d[@"marked_as_ads"]) || VKSTIsTruthy(d[@"marked_as_ad"]) ||
        VKSTIsTruthy(d[@"is_ad"]) || VKSTIsTruthy(d[@"is_ads"]) ||
        VKSTIsTruthy(d[@"is_advertisement"]) || VKSTIsTruthy(d[@"is_advertising"]) ||
        VKSTIsTruthy(d[@"is_promo"]) || VKSTIsTruthy(d[@"is_clip_ad"]) ||
        VKSTIsTruthy(d[@"is_ads_clip"]) || VKSTIsTruthy(d[@"is_ad_clip"]) ||
        VKSTIsTruthy(d[@"is_promo_clip"]) || VKSTIsTruthy(d[@"try_yandex"]) ||
        VKSTIsTruthy(d[@"try_applovin"])) {
        return NO;
    }
    if (d[@"ads_id1"] != nil || d[@"ads_id2"] != nil) return NO;
    id tObj = d[@"type"];
    NSString *t = [tObj isKindOfClass:[NSString class]] ? [(NSString *)tObj lowercaseString] : @"";
    if (t.length > 0 && ([t containsString:@"ad"] || [t containsString:@"promo"])) return NO;
    if (d[@"player"] != nil || d[@"files"] != nil || d[@"first_frame"] != nil) return YES;
    if (d[@"id"] != nil && d[@"owner_id"] != nil && d[@"title"] != nil &&
        (d[@"duration"] != nil || d[@"views"] != nil || d[@"count"] != nil)) {
        return YES;
    }
    return NO;
}

static BOOL VKSTIsAudioOrPlaylistDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    if (d[@"artist"] != nil || d[@"audio_id"] != nil || d[@"track_code"] != nil ||
        d[@"main_artists"] != nil || d[@"audios"] != nil || d[@"tracks"] != nil) {
        return YES;
    }
    if (d[@"url"] != nil && d[@"duration"] != nil) return YES;
    if (d[@"title"] != nil && (d[@"count"] != nil || d[@"owner_id"] != nil) && d[@"ads_id1"] == nil) {
        NSString *t = [d[@"type"] isKindOfClass:[NSString class]] ? [(NSString *)d[@"type"] lowercaseString] : @"";
        if (t.length == 0 || [t isEqualToString:@"audio"] || [t isEqualToString:@"playlist"] || [t isEqualToString:@"album"]) {
            return YES;
        }
    }
    return NO;
}

static BOOL VKSTIsMusicStrictAdDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    if (VKSTIsAudioOrPlaylistDict(d)) return NO;
    if (VKSTIsTruthy(d[@"is_ad"]) || VKSTIsTruthy(d[@"is_advertisement"])) return YES;
    if ([d[@"ad_data"] isKindOfClass:[NSDictionary class]] || [d[@"advertisement"] isKindOfClass:[NSDictionary class]]) return YES;
    NSString *t = [d[@"type"] isKindOfClass:[NSString class]] ? [(NSString *)d[@"type"] lowercaseString] : nil;
    if (t.length > 0 && ([t isEqualToString:@"ads"] || [t isEqualToString:@"ad"] || [t isEqualToString:@"advertisement"] || [t isEqualToString:@"audio_ad"] || [t isEqualToString:@"video_ad"] || [t hasPrefix:@"ads_"])) {
        return YES;
    }
    return NO;
}

static BOOL VKSTIsRecDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    id tObj = d[@"type"];
    NSString *t = [tObj isKindOfClass:[NSString class]] ? [(NSString *)tObj lowercaseString] : @"";
    if ([t isEqualToString:@"short_video"] || [t isEqualToString:@"clip"] || [t isEqualToString:@"video"]) return NO;
    if (t.length > 0) {
        static NSSet<NSString *> *sRecTypes;
        static dispatch_once_t onceRT;
        dispatch_once(&onceRT, ^{
            sRecTypes = [NSSet setWithArray:@[
                @"discover", @"discover_stories", @"recommended_stories", @"interesting_stories",
                @"videos_promo", @"recommended_videos", @"vk_video_promo", @"videos_for_you", @"video_news_monotheme",
                @"clips_block", @"feed_clips_block", @"recommended_clips", @"short_videos_block", @"short_video_block",
                @"clips_challenges", @"clips_retention", @"media_discover", @"discover_media_block",
                @"shops", @"shops_block", @"feed_shops", @"feed_shops_block", @"shops_carousel", @"ugc_shops",
                @"market_clips", @"market_videos", @"market_items", @"market_carousel", @"market_promo",
                @"products_carousel", @"shopping", @"goods_block", @"clips_with_products", @"short_videos_with_products",
                @"recommended_groups", @"recommended_channels", @"feed_recommended_channels_block",
                @"friends_recommendations", @"friends_recomm", @"recommended_artists", @"recommended_playlists",
                @"recommended_narratives", @"recommended_chats", @"recommended_mini_apps", @"recommended_games",
                @"interesting_pages", @"experts_card", @"tags_suggestions", @"situational_theme",
                @"digest", @"dzen_compilation", @"dzen_block", @"dzenblock", @"dzen_top_stories",
                @"dzen_story_news", @"clips_ozon", @"clipsozon", @"clips_shops", @"clipsshops",
                @"feed_shops_posts_block", @"feedshopspostsblock", @"youla_carousel", @"youla_groups_block",
                @"market_groups_block", @"uxpoll_block", @"uxpolls_block", @"authors_rec", @"user_rec",
                @"friends_entrypoints", @"audios_for_you_block", @"playlists_for_you_block",
                @"videos_for_you_block", @"mini_apps_carousel", @"recommended_games_carousel",
                @"games_carousel", @"liked_by_friends_groups", @"holiday_friends", @"achievement_game",
                @"bookmark_game", @"feedback_poll", @"info_block", @"generic_webview_block",
                @"recommendedchannels"
            ]];
        });
        if ([sRecTypes containsObject:t] || [t containsString:@"shop"] || [t containsString:@"ozon"]) return YES;
    }
    id cap = d[@"caption"];
    if ([cap isKindOfClass:[NSDictionary class]]) {
        id ct = ((NSDictionary *)cap)[@"type"];
        if ([ct isKindOfClass:[NSString class]]) {
            NSString *cts = [(NSString *)ct lowercaseString];
            if ([cts isEqualToString:@"recommendation"] || [cts isEqualToString:@"recommended"]) return YES;
        }
    }
    BOOL isPostLike = ([t isEqualToString:@"post"] || d[@"post_id"] != nil || d[@"post_type"] != nil || d[@"source_id"] != nil);
    if (!isPostLike) {
        if (VKSTIsTruthy(d[@"is_discover"]) || VKSTIsTruthy(d[@"is_recommended"]) ||
            VKSTIsTruthy(d[@"is_recommended_type"]) || VKSTIsTruthy(d[@"is_recommendation"])) return YES;
        NSString *title = VKSTExtractBlockTitle(d);
        if (title.length > 0) {
            NSString *tl = title.lowercaseString;
            if ([tl containsString:@"шопс"] || [tl containsString:@"рекомендуем в vk"]) return YES;
        }
    } else {
        if (VKSTIsTruthy(d[@"suggest_subscribe"]) || VKSTIsTruthy(d[@"can_remove_from_recommendations"]) ||
            VKSTIsTruthy(d[@"is_recommendation"])) return YES;
        id ri = d[@"recommendation_info"];
        if (([ri isKindOfClass:[NSDictionary class]] && [(NSDictionary *)ri count] > 0) ||
            ([ri isKindOfClass:[NSString class]] && [(NSString *)ri length] > 0)) return YES;
        id riu = d[@"recommendation_info_url"];
        if ([riu isKindOfClass:[NSString class]] && [(NSString *)riu length] > 0) return YES;
    }
    return NO;
}

static BOOL VKSTIsMenuKeepType(NSString *t) {
    if (t.length == 0) return NO;
    return ([t isEqualToString:@"services_menu"] || [t isEqualToString:@"servicesmenu"] ||
            [t isEqualToString:@"showcase_menu"] || [t isEqualToString:@"showcasemenu"] ||
            [t isEqualToString:@"showcase_menu_item"] || [t isEqualToString:@"showcasemenuitem"] ||
            [t isEqualToString:@"menu"] || [t isEqualToString:@"customizable_menu"] ||
            [t isEqualToString:@"customizablemenu"] || [t isEqualToString:@"menu_item"] ||
            [t isEqualToString:@"menuitem"] || [t isEqualToString:@"client_menu"] ||
            [t isEqualToString:@"clientmenu"] || [t isEqualToString:@"custom_item"] ||
            [t isEqualToString:@"customitem"]);
}

static BOOL VKSTIsMenuJunkSectionType(NSString *t) {
    if (t.length == 0 || VKSTIsMenuKeepType(t)) return NO;
    static NSSet<NSString *> *sJunkTypes;
    static dispatch_once_t onceMJ;
    dispatch_once(&onceMJ, ^{
        sJunkTypes = [NSSet setWithArray:@[
            @"half_tile", @"halftile", @"mini_widgets", @"miniwidgets", @"mini_widget_item", @"miniwidgetitem",
            @"onboarding_panel", @"onboardingpanel", @"promo", @"scroll",
            @"section_grid", @"sectiongrid", @"section_poster", @"sectionposter",
            @"section_scroll", @"sectionscroll", @"section_video_banner", @"sectionvideobanner",
            @"tile", @"subscribe_tile", @"subscribetile", @"action_tile", @"actiontile",
            @"market_tile", @"markettile", @"universal_full_width", @"universalfullwidth",
            @"universal_card", @"universalcard", @"universal_counter", @"universalcounter",
            @"universal_grid", @"universalgrid", @"universal_informer", @"universalinformer",
            @"universal_internal", @"universalinternal", @"universal_placeholder", @"universalplaceholder",
            @"universal_scroll", @"universalscroll", @"universal_table", @"universaltable",
            @"ozon", @"ozon_section_scroll", @"ads_easy_promote", @"afisha", @"assistant", @"assistant_v2",
            @"birthdays", @"coupon", @"covid_dynamic", @"delivery_club", @"dock_block",
            @"exchange_rates", @"greeting", @"greeting_v2", @"holiday", @"horizontal_button_scroll",
            @"informer", @"vk_run", @"vk_taxi", @"vkpay_slim", @"weather",
            @"widget_skeleton", @"widgets_settings", @"widget_settings", @"calls", @"vk_calls",
            @"miniapps", @"mini_apps", @"games"
        ]];
    });
    if ([sJunkTypes containsObject:t]) return YES;
    return ([t containsString:@"widget"] || [t containsString:@"promo"] || [t containsString:@"banner"] ||
            [t containsString:@"ozon"] || [t containsString:@"skeleton"] || [t containsString:@"onboarding"] ||
            [t containsString:@"recommend"] || [t containsString:@"sticker"]);
}

static BOOL VKSTIsMenuJunkDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    if (d[@"services_menu"] != nil || d[@"servicesMenu"] != nil ||
        d[@"showcase_menu"] != nil || d[@"showcaseMenu"] != nil) return NO;
    id tObj = d[@"type"];
    NSString *t = [tObj isKindOfClass:[NSString class]] ? [(NSString *)tObj lowercaseString] : @"";
    if (VKSTIsMenuKeepType(t)) return NO;
    if (t.length > 0 && VKSTIsMenuJunkSectionType(t)) return YES;
    if (VKSTIsTruthy(d[@"is_promo"]) ||
        d[@"half_tile"] != nil || d[@"halfTile"] != nil ||
        d[@"mini_widgets"] != nil || d[@"miniWidgets"] != nil ||
        d[@"onboarding_panel"] != nil || d[@"onboardingPanel"] != nil ||
        d[@"section_grid"] != nil || d[@"sectionGrid"] != nil ||
        d[@"section_poster"] != nil || d[@"sectionPoster"] != nil ||
        d[@"section_scroll"] != nil || d[@"sectionScroll"] != nil ||
        d[@"section_video_banner"] != nil || d[@"sectionVideoBanner"] != nil ||
        d[@"universal_full_width"] != nil || d[@"universalFullWidth"] != nil ||
        d[@"mini_widget_item"] != nil || d[@"miniWidgetItem"] != nil ||
        d[@"subscribe_tile"] != nil || d[@"subscribeTile"] != nil ||
        (d[@"tile"] != nil && d[@"menu"] == nil) ||
        (d[@"promo"] != nil && d[@"menu"] == nil)) return YES;
    NSString *title = VKSTExtractBlockTitle(d);
    if (title.length > 0) {
        NSString *tl = title.lowercaseString;
        static NSArray<NSString *> *sJunkTitles;
        static dispatch_once_t onceJT;
        dispatch_once(&onceJT, ^{
            sJunkTitles = @[
                @"новые сервисы", @"популярные стикеры", @"выбор редакции",
                @"игры: рекомендации", @"популярные сервисы", @"настроить виджеты",
                @"больше сервисов", @"плейлист", @"звонки вконтакте", @"erid:"
            ];
        });
        for (NSString *jt in sJunkTitles) {
            if ([tl containsString:jt]) return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *VKSTAdDelKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[
            @"audio_ad_params", @"audioAdParams", @"audio_ad_config", @"audioAdConfig",
            @"video_ads", @"video_ads_info", @"stories_ads", @"story_ads", @"story_ads_settings",
            @"promo_data", @"ads_settings", @"clips_ads_features", @"ads_features", @"companion_banner",
            @"ad_overlay", @"feed_ads", @"clips_ads", @"ads_block", @"ad_data", @"ad_data_impression",
            @"ad_events", @"promo_banner", @"info_banner", @"ad_banner", @"fullscreen_banner",
            @"fullscreen_banners", @"stickers_promotion",
            @"subscription_banner", @"stats_pixels", @"ad_pixels", @"ads_debug",
            @"preroll", @"midroll", @"postroll", @"instream_ads"
        ];
    });
    return keys;
}

static NSArray<NSString *> *VKSTAdArrKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[
            @"banners", @"promo_banners", @"info_banners", @"ad_banners",
            @"catalog_ad_blocks", @"video_banners", @"stickers_banners", @"ads"
        ];
    });
    return keys;
}

static NSArray<NSString *> *VKSTMenuArrKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[
            @"widgets", @"mini_widgets", @"miniWidgets", @"universal_widgets", @"universalWidgets",
            @"explore_widgets", @"exploreWidgets", @"promo_widgets", @"promoWidgets",
            @"superapp_widgets", @"superappWidgets", @"recommended_apps", @"recommendedApps",
            @"recommended_mini_apps", @"recommendedMiniApps", @"games_recommendations",
            @"new_apps", @"popular_apps", @"editors_choice", @"stickers_packs",
            @"promo_blocks", @"recs", @"recommendations", @"coupons", @"fintech"
        ];
    });
    return keys;
}

static NSArray<NSString *> *VKSTMenuDelKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[@"greeting", @"snow", @"vkvideo_banner", @"birthday_present", @"onboarding_panel", @"onboardingPanel"];
    });
    return keys;
}

static NSSet<NSString *> *VKSTSkipRecurseKeys(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            @"profiles", @"groups", @"attachments", @"sizes", @"orig_photo", @"photo", @"image", @"images",
            @"icons", @"comments", @"likes", @"reposts", @"views", @"reactions", @"donut", @"geo", @"place",
            @"copyright", @"post_source", @"activity", @"header_meta", @"footer", @"buttons", @"text_entities",
            @"mentions", @"links", @"copy_history", @"first_frame", @"files", @"owner_state", @"action"
        ]];
    });
    return keys;
}

static BOOL VKSTDictLooksLikeMenu(NSDictionary *d) {
    if (!VKSTCleanMenuEnabled() || ![d isKindOfClass:[NSDictionary class]]) return NO;
    if (d[@"superapp_menu"] != nil || d[@"mini_widgets"] != nil || d[@"miniWidgets"] != nil ||
        d[@"universal_widgets"] != nil || d[@"universalWidgets"] != nil ||
        d[@"explore_widgets"] != nil || d[@"exploreWidgets"] != nil ||
        d[@"promo_widgets"] != nil || d[@"promoWidgets"] != nil ||
        d[@"superapp_widgets"] != nil || d[@"superappWidgets"] != nil) return YES;
    if (d[@"menu"] != nil && (d[@"widgets"] != nil || d[@"sections"] != nil || d[@"blocks"] != nil)) return YES;
    id sections = d[@"sections"];
    if ([sections isKindOfClass:[NSArray class]]) {
        if (d[@"widgets"] != nil || d[@"mini_widgets"] != nil || d[@"miniWidgets"] != nil) return YES;
        NSArray *arr = (NSArray *)sections;
        NSUInteger limit = MIN(arr.count, (NSUInteger)20);
        for (NSUInteger i = 0; i < limit; i++) {
            id it = arr[i];
            if (![it isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *sd = (NSDictionary *)it;
            if (sd[@"services_menu"] != nil || sd[@"servicesMenu"] != nil ||
                sd[@"showcase_menu"] != nil || sd[@"showcaseMenu"] != nil ||
                sd[@"half_tile"] != nil || sd[@"halfTile"] != nil ||
                sd[@"onboarding_panel"] != nil || sd[@"onboardingPanel"] != nil ||
                sd[@"universal_full_width"] != nil || sd[@"universalFullWidth"] != nil) return YES;
            id tObj = sd[@"type"];
            if ([tObj isKindOfClass:[NSString class]]) {
                NSString *t = [(NSString *)tObj lowercaseString];
                if (VKSTIsMenuKeepType(t)) return YES;
            }
        }
    }
    return NO;
}

static void VKSTSanitizeJSON(id obj, BOOL ads, BOOL tel, BOOL menu, BOOL recs, BOOL isMusic, BOOL *mod, NSInteger depth) {
    if (!obj || depth > 16) return;
    if ([obj isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *d = obj;
        if (d.count == 0) return;
        BOOL isMenu = menu || VKSTDictLooksLikeMenu(d);
        if (ads) {
            if (!isMusic) {
                for (NSString *k in VKSTAdDelKeys()) {
                    if (d[k]) { [d removeObjectForKey:k]; *mod = YES; }
                }
            }
            if (!isMusic && [d[@"ads"] isKindOfClass:[NSDictionary class]]) {
                [d removeObjectForKey:@"ads"]; *mod = YES;
            }
            if (!isMusic) {
                for (NSString *k in VKSTAdArrKeys()) {
                    if ([d[k] isKindOfClass:[NSArray class]] && [(NSArray *)d[k] count] > 0) {
                        d[k] = [NSMutableArray array]; *mod = YES;
                    }
                }
            }
        }
        if (tel) {
            if (VKSTIsTruthy(d[@"need_my_tracker"])) { d[@"need_my_tracker"] = @NO; *mod = YES; }
            if (VKSTIsTruthy(d[@"needMyTracker"]))   { d[@"needMyTracker"] = @NO; *mod = YES; }
        }
        for (NSString *vk in @[@"audio_pause_music_with_vpn", @"video_vpn_physical_interface", @"video_anon_vpn_phys_interface"]) {
            if (VKSTIsTruthy(d[vk])) { d[vk] = @NO; *mod = YES; }
        }
        if (isMenu) {
            for (NSString *k in VKSTMenuArrKeys()) {
                if ([d[k] isKindOfClass:[NSArray class]] && [(NSArray *)d[k] count] > 0) {
                    d[k] = [NSMutableArray array]; *mod = YES;
                }
            }
            for (NSString *k in VKSTMenuDelKeys()) {
                if (d[k]) { [d removeObjectForKey:k]; *mod = YES; }
            }
        }
        NSSet<NSString *> *skip = VKSTSkipRecurseKeys();
        for (NSString *k in [d.allKeys copy]) {
            if ([skip containsObject:k]) continue;
            id val = d[k];
            if ([val isKindOfClass:[NSMutableDictionary class]] || [val isKindOfClass:[NSMutableArray class]]) {
                VKSTSanitizeJSON(val, ads, tel, isMenu, recs, isMusic, mod, depth + 1);
            }
        }
    } else if ([obj isKindOfClass:[NSMutableArray class]]) {
        NSMutableArray *arr = obj;
        NSMutableIndexSet *rm = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 0; i < arr.count; i++) {
            id it = arr[i];
            BOOL isDict = [it isKindOfClass:[NSMutableDictionary class]];
            BOOL keepMedia = isDict && ((isMusic && VKSTIsAudioOrPlaylistDict(it)) || VKSTIsRegularVideoDict(it));
            BOOL itemIsAd = isDict && !keepMedia && ads && (isMusic ? VKSTIsMusicStrictAdDict(it) : VKSTIsAdDict(it));
            if (isDict && !keepMedia && (itemIsAd || (recs && VKSTIsRecDict(it)) || (menu && VKSTIsMenuJunkDict(it)))) {
                [rm addIndex:i];
            } else if ([it isKindOfClass:[NSMutableDictionary class]] || [it isKindOfClass:[NSMutableArray class]]) {
                VKSTSanitizeJSON(it, ads, tel, menu, recs, isMusic, mod, depth + 1);
            }
        }
        if (rm.count > 0) { [arr removeObjectsAtIndexes:rm]; *mod = YES; }
    }
}

static BOOL VKSTIsMusicMethod(NSString *m) {
    if (m.length == 0) return NO;
    return [m hasPrefix:@"audio."] || [m hasPrefix:@"catalog.getaudio"] || [m hasPrefix:@"catalog.getplaylist"] || [m hasPrefix:@"catalog.getmusic"] || [m hasPrefix:@"catalog.getsection"] || [m hasPrefix:@"catalog.getblockitems"] || [m hasPrefix:@"music."];
}

static BOOL VKSTIsMusicPayload(NSString *m, id obj) {
    if ([m hasPrefix:@"audio."] || [m hasPrefix:@"catalog.getaudio"] || [m hasPrefix:@"catalog.getplaylist"] || [m hasPrefix:@"catalog.getmusic"] || [m hasPrefix:@"music."]) return YES;
    NSDictionary *rd = nil;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        id r = ((NSDictionary *)obj)[@"response"];
        rd = [r isKindOfClass:[NSDictionary class]] ? (NSDictionary *)r : (NSDictionary *)obj;
    }
    if ([m hasPrefix:@"catalog.getsection"]) {
        return rd ? (rd[@"videos"] == nil) : YES;
    }
    NSDictionary *sec = [rd[@"section"] isKindOfClass:[NSDictionary class]] ? rd[@"section"] : nil;
    NSDictionary *cat = [rd[@"catalog"] isKindOfClass:[NSDictionary class]] ? rd[@"catalog"] : nil;
    if (rd && rd[@"videos"] == nil &&
        (rd[@"catalog_banners"] != nil || rd[@"audios"] != nil || rd[@"playlists"] != nil ||
         rd[@"playlist"] != nil || rd[@"tracks"] != nil || rd[@"podcasts"] != nil || rd[@"radio_stations"] != nil ||
         rd[@"artists"] != nil || rd[@"recommended_playlists"] != nil || rd[@"curator"] != nil || rd[@"music_owners"] != nil ||
         sec[@"playlists"] != nil || sec[@"audios"] != nil || sec[@"artists"] != nil ||
         cat[@"playlists"] != nil || cat[@"audios"] != nil || cat[@"artists"] != nil)) {
        return YES;
    }
    return NO;
}

static BOOL VKSTShouldFilterRecsForMethod(NSString *m) {
    if (!VKSTHideRecsEnabled()) return NO;
    if (m.length == 0) return YES;
    return !([m hasPrefix:@"clips."] || [m hasPrefix:@"shortvideo."] || [m hasPrefix:@"discover."] ||
             [m hasPrefix:@"search."] || VKSTIsMusicMethod(m));
}

static void VKSTLogResponseSummary(NSString *src, NSString *method, id origObj, id cleanObj, BOOL mod) {
    if (![VKSTLogger isEnabled]) return;
    if ([origObj isKindOfClass:[NSDictionary class]] && [((NSDictionary *)origObj)[@"error"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *errD = ((NSDictionary *)origObj)[@"error"];
        VKSTLog(@"RESP_ERR", @"%@ m=%@ code=%@ msg=%@", src, method.length ? method : @"-", errD[@"error_code"] ?: @"-", errD[@"error_msg"] ?: @"-");
        return;
    }
    if ([method hasPrefix:@"messages."]) return;
    NSDictionary *origR = nil;
    NSDictionary *cleanR = nil;
    if ([origObj isKindOfClass:[NSDictionary class]]) {
        id r = ((NSDictionary *)origObj)[@"response"];
        origR = [r isKindOfClass:[NSDictionary class]] ? (NSDictionary *)r : (NSDictionary *)origObj;
    }
    if ([cleanObj isKindOfClass:[NSDictionary class]]) {
        id r = ((NSDictionary *)cleanObj)[@"response"];
        cleanR = [r isKindOfClass:[NSDictionary class]] ? (NSDictionary *)r : (NSDictionary *)cleanObj;
    }
    if (!origR || !cleanR) return;
    if (origR[@"messages"] != nil || origR[@"conversations"] != nil) return;
    BOOL isInteresting = mod || [method hasPrefix:@"newsfeed."] || [method containsString:@"superapp"] || [method hasPrefix:@"menu."] || [method hasPrefix:@"catalog."] || [method hasPrefix:@"apps."] || origR[@"next_from"] != nil || origR[@"widgets"] != nil || origR[@"mini_widgets"] != nil || origR[@"superapp_menu"] != nil;
    if (!isInteresting) return;
    NSUInteger bItems = [origR[@"items"] isKindOfClass:[NSArray class]] ? [(NSArray *)origR[@"items"] count] : 0;
    NSUInteger aItems = [cleanR[@"items"] isKindOfClass:[NSArray class]] ? [(NSArray *)cleanR[@"items"] count] : 0;
    BOOL hasNext = (cleanR[@"next_from"] != nil);
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (id k in cleanR) {
        if ([k isKindOfClass:[NSString class]]) {
            [keys addObject:(NSString *)k];
            if (keys.count >= 8) break;
        }
    }
    NSString *cat = ([method containsString:@"superapp"] || [method hasPrefix:@"menu."] || origR[@"widgets"] != nil || origR[@"mini_widgets"] != nil || origR[@"superapp_menu"] != nil) ? @"MENU" : (([method hasPrefix:@"newsfeed."] || origR[@"next_from"] != nil) ? @"FEED" : @"RESP");
    VKSTLog(cat, @"%@ m=%@ mod=%d items=%lu->%lu next=%d keys=[%@]", src, method.length ? method : @"-", mod ? 1 : 0, (unsigned long)bItems, (unsigned long)aItems, hasNext ? 1 : 0, [keys componentsJoinedByString:@","]);
}

static BOOL VKSTIsAuthPayload(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *d = (NSDictionary *)obj;
    return (d[@"access_token"] != nil || d[@"validation_sid"] != nil || d[@"captcha_sid"] != nil);
}

static BOOL VKSTShouldSkipParsedPayload(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *d = (NSDictionary *)obj;
    if (d.count == 0) return YES;
    if (d[@"updates"] != nil || d[@"pts"] != nil || d[@"new_pts"] != nil) return YES;
    if ((d[@"messages"] != nil || d[@"conversations"] != nil) && d[@"ads"] == nil) return YES;
    id resp = d[@"response"];
    if ([resp isKindOfClass:[NSNumber class]] || [resp isKindOfClass:[NSString class]]) return YES;
    if ([resp isKindOfClass:[NSDictionary class]]) {
        NSDictionary *r = (NSDictionary *)resp;
        if (r.count == 0) return YES;
        if (r[@"pts"] != nil || r[@"new_pts"] != nil || r[@"updates"] != nil) return YES;
        if ((r[@"messages"] != nil || r[@"conversations"] != nil) && r[@"ads"] == nil) return YES;
    }
    return NO;
}

static BOOL VKSTCanTagObject(id obj) {
    if (!obj) return NO;
    if ([obj isKindOfClass:[NSArray class]]) return [(NSArray *)obj count] > 0;
    if ([obj isKindOfClass:[NSDictionary class]]) return [(NSDictionary *)obj count] > 0;
    if ([obj isKindOfClass:[NSData class]]) return [(NSData *)obj length] > 0;
    return YES;
}

static NSData *VKSTFilterResponseDataWithFlag(NSData *data, NSURLRequest *req, NSData *extraBody, BOOL *outWasJSON) {
    if (outWasJSON) *outWasJSON = NO;
    if (!data || data.length < 2 || data.length > 8 * 1024 * 1024) return data;
    if (objc_getAssociatedObject(data, "vkst_json_cleaned")) {
        if (outWasJSON) *outWasJSON = YES;
        return data;
    }
    if (req.URL && !VKSTShouldFilterResponseURL(req.URL)) return data;
    if (!VKSTAdBlockEnabled() && !VKSTTelemetryBlockEnabled() && !VKSTCleanMenuEnabled() && !VKSTHideRecsEnabled()) return data;
    NSString *m = req.URL ? (VKSTExtractMethod(req.URL) ?: @"") : @"";
    if ([m hasPrefix:@"messages."]) return data;
    const uint8_t *b = (const uint8_t *)data.bytes;
    NSUInteger i = 0;
    while (i < data.length && b[i] <= 0x20) i++;
    if (i >= data.length || (b[i] != '{' && b[i] != '[')) return data;
    NSData *resultData = data;
    BOOL handledJSON = NO;
    @autoreleasepool {
        id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if ([json isKindOfClass:[NSMutableDictionary class]] || [json isKindOfClass:[NSMutableArray class]]) {
            if (VKSTIsAuthPayload(json) || VKSTShouldSkipParsedPayload(json)) {
                handledJSON = YES;
            } else {
                NSData *reqBody = extraBody ?: req.HTTPBody;
                BOOL isMusic = VKSTIsMusicPayload(m, json);
                BOOL isMenu = !isMusic && VKSTCleanMenuEnabled() && ([m containsString:@"superapp"] || [m hasPrefix:@"menu."] || [m hasPrefix:@"apps."] || [m isEqualToString:@"catalog.getsuperapp"] ||
                              VKSTDataContainsMethod(reqBody, @"superapp") || VKSTQueryContainsMethod(req.URL, @"superapp"));
                NSUInteger bItems = 0;
                if ([json isKindOfClass:[NSDictionary class]] && [json[@"response"] isKindOfClass:[NSDictionary class]] && [json[@"response"][@"items"] isKindOfClass:[NSArray class]]) {
                    bItems = [(NSArray *)json[@"response"][@"items"] count];
                }
                BOOL mod = NO;
                VKSTSanitizeJSON(json, VKSTAdBlockEnabled(), VKSTTelemetryBlockEnabled(), isMenu, (!isMusic && VKSTShouldFilterRecsForMethod(m)), isMusic, &mod, 0);
                if ([VKSTLogger isEnabled] && (mod || [m hasPrefix:@"newsfeed."] || isMenu)) {
                    NSUInteger aItems = ([json isKindOfClass:[NSDictionary class]] && [json[@"response"] isKindOfClass:[NSDictionary class]] && [json[@"response"][@"items"] isKindOfClass:[NSArray class]]) ? [(NSArray *)json[@"response"][@"items"] count] : 0;
                    BOOL hasNext = ([json isKindOfClass:[NSDictionary class]] && [json[@"response"] isKindOfClass:[NSDictionary class]] && json[@"response"][@"next_from"] != nil);
                    VKSTLog(isMenu ? @"MENU" : @"FEED", @"json m=%@ mod=%d items=%lu->%lu next=%d", m, mod ? 1 : 0, (unsigned long)bItems, (unsigned long)aItems, hasNext ? 1 : 0);
                }
                if (!mod) {
                    objc_setAssociatedObject(data, "vkst_json_cleaned", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    handledJSON = YES;
                } else {
                    NSData *out = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
                    if (out.length > 0) {
                        __atomic_fetch_add(&gCleanedResponsesCount, 1, __ATOMIC_RELAXED);
                        objc_setAssociatedObject(out, "vkst_json_cleaned", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        resultData = out;
                        handledJSON = YES;
                    }
                }
            }
        }
    }
    if (outWasJSON) *outWasJSON = handledJSON;
    return resultData;
}

static NSData *VKSTFilterResponseData(NSData *data, NSURLRequest *req, NSData *extraBody) {
    return VKSTFilterResponseDataWithFlag(data, req, extraBody, NULL);
}

static id VKSTSanitizeAnyObject(id obj, BOOL ads, BOOL tel, BOOL menu, BOOL recs, BOOL isMusic, BOOL *mod, NSInteger depth) {
    if (!obj || depth > 16) return obj;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = (NSDictionary *)obj;
        if (d.count == 0) return obj;
        BOOL isMenu = menu || VKSTDictLooksLikeMenu(d);
        NSMutableDictionary *mut = nil;
        if (ads) {
            if (!isMusic) {
                for (NSString *k in VKSTAdDelKeys()) {
                    if (d[k]) {
                        if (!mut) mut = [d mutableCopy];
                        [mut removeObjectForKey:k];
                        *mod = YES;
                    }
                }
            }
            id adsVal = mut ? mut[@"ads"] : d[@"ads"];
            if (!isMusic && [adsVal isKindOfClass:[NSDictionary class]]) {
                if (!mut) mut = [d mutableCopy];
                [mut removeObjectForKey:@"ads"];
                *mod = YES;
            }
            if (!isMusic) {
                for (NSString *k in VKSTAdArrKeys()) {
                    id cur = mut ? mut[k] : d[k];
                    if ([cur isKindOfClass:[NSArray class]] && [(NSArray *)cur count] > 0) {
                        if (!mut) mut = [d mutableCopy];
                        mut[k] = @[];
                        *mod = YES;
                    }
                }
            }
        }
        if (tel) {
            if (VKSTIsTruthy(d[@"need_my_tracker"])) {
                if (!mut) mut = [d mutableCopy];
                mut[@"need_my_tracker"] = @NO;
                *mod = YES;
            }
            if (VKSTIsTruthy(d[@"needMyTracker"])) {
                if (!mut) mut = [d mutableCopy];
                mut[@"needMyTracker"] = @NO;
                *mod = YES;
            }
        }
        for (NSString *vk in @[@"audio_pause_music_with_vpn", @"video_vpn_physical_interface", @"video_anon_vpn_phys_interface"]) {
            id cur = mut ? mut[vk] : d[vk];
            if (VKSTIsTruthy(cur)) {
                if (!mut) mut = [d mutableCopy];
                mut[vk] = @NO;
                *mod = YES;
            }
        }
        if (isMenu) {
            for (NSString *k in VKSTMenuArrKeys()) {
                id cur = mut ? mut[k] : d[k];
                if ([cur isKindOfClass:[NSArray class]] && [(NSArray *)cur count] > 0) {
                    if (!mut) mut = [d mutableCopy];
                    mut[k] = @[];
                    *mod = YES;
                }
            }
            for (NSString *k in VKSTMenuDelKeys()) {
                id cur = mut ? mut[k] : d[k];
                if (cur) {
                    if (!mut) mut = [d mutableCopy];
                    [mut removeObjectForKey:k];
                    *mod = YES;
                }
            }
        }
        NSSet<NSString *> *skip = VKSTSkipRecurseKeys();
        for (id k in d) {
            if ([k isKindOfClass:[NSString class]] && [skip containsObject:(NSString *)k]) continue;
            id val = mut ? mut[k] : d[k];
            if (!val) continue;
            if ([val isKindOfClass:[NSDictionary class]] || [val isKindOfClass:[NSArray class]]) {
                BOOL childMod = NO;
                id cleaned = VKSTSanitizeAnyObject(val, ads, tel, isMenu, recs, isMusic, &childMod, depth + 1);
                if (childMod) {
                    if (!mut) mut = [d mutableCopy];
                    mut[k] = cleaned;
                    *mod = YES;
                }
            }
        }
        return mut ?: obj;
    } else if ([obj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)obj;
        NSMutableArray *mut = nil;
        NSUInteger count = arr.count;
        for (NSUInteger i = 0; i < count; i++) {
            id it = arr[i];
            BOOL isDict = [it isKindOfClass:[NSDictionary class]];
            BOOL keepMedia = isDict && ((isMusic && VKSTIsAudioOrPlaylistDict((NSDictionary *)it)) || VKSTIsRegularVideoDict((NSDictionary *)it));
            BOOL itemIsAd = isDict && !keepMedia && ads && (isMusic ? VKSTIsMusicStrictAdDict((NSDictionary *)it) : VKSTIsAdDict((NSDictionary *)it));
            if (isDict && !keepMedia && (itemIsAd || (recs && VKSTIsRecDict((NSDictionary *)it)) || (menu && VKSTIsMenuJunkDict((NSDictionary *)it)))) {
                if (!mut) {
                    mut = [NSMutableArray arrayWithCapacity:count];
                    for (NSUInteger j = 0; j < i; j++) [mut addObject:arr[j]];
                }
                *mod = YES;
                continue;
            }
            id outItem = it;
            if ([it isKindOfClass:[NSDictionary class]] || [it isKindOfClass:[NSArray class]]) {
                BOOL childMod = NO;
                outItem = VKSTSanitizeAnyObject(it, ads, tel, menu, recs, isMusic, &childMod, depth + 1);
                if (childMod) {
                    if (!mut) {
                        mut = [NSMutableArray arrayWithCapacity:count];
                        for (NSUInteger j = 0; j < i; j++) [mut addObject:arr[j]];
                    }
                    *mod = YES;
                }
            }
            if (mut) [mut addObject:outItem];
        }
        return mut ?: obj;
    }
    return obj;
}

static id VKSTCleanParsedResponse(id obj, NSURLRequest *req) {
    if (!obj || (!VKSTAdBlockEnabled() && !VKSTTelemetryBlockEnabled() && !VKSTCleanMenuEnabled() && !VKSTHideRecsEnabled())) return obj;
    if (![obj isKindOfClass:[NSDictionary class]] && ![obj isKindOfClass:[NSArray class]]) return obj;
    if (!VKSTCanTagObject(obj)) return obj;
    if (objc_getAssociatedObject(obj, "vkst_resp_cleaned")) return obj;
    if (req.URL && !VKSTShouldFilterResponseURL(req.URL)) return obj;
    if (VKSTIsAuthPayload(obj) || VKSTShouldSkipParsedPayload(obj)) return obj;
    NSString *m = req.URL ? (VKSTExtractMethod(req.URL) ?: @"") : @"";
    if ([m hasPrefix:@"messages."]) return obj;
    id resultObj = obj;
    @autoreleasepool {
        BOOL isMusic = VKSTIsMusicPayload(m, obj);
        BOOL looksMenu = !isMusic && ([obj isKindOfClass:[NSDictionary class]] && VKSTDictLooksLikeMenu((NSDictionary *)obj));
        if (!isMusic && !looksMenu && [obj isKindOfClass:[NSDictionary class]] && [((NSDictionary *)obj)[@"response"] isKindOfClass:[NSDictionary class]]) {
            looksMenu = VKSTDictLooksLikeMenu((NSDictionary *)((NSDictionary *)obj)[@"response"]);
        }
        BOOL isMenu = !isMusic && VKSTCleanMenuEnabled() && (looksMenu || [m containsString:@"superapp"] || [m hasPrefix:@"menu."] || [m hasPrefix:@"apps."] || [m isEqualToString:@"catalog.getsuperapp"] || VKSTDataContainsMethod(req.HTTPBody, @"superapp") || VKSTQueryContainsMethod(req.URL, @"superapp"));
        BOOL mod = NO;
        id cleaned = VKSTSanitizeAnyObject(obj, VKSTAdBlockEnabled(), VKSTTelemetryBlockEnabled(), isMenu, (!isMusic && VKSTShouldFilterRecsForMethod(m)), isMusic, &mod, 0);
        VKSTLogResponseSummary(req ? @"kit" : @"mp", m, obj, cleaned, mod);
        if (mod) {
            __atomic_fetch_add(&gCleanedResponsesCount, 1, __ATOMIC_RELAXED);
            if (VKSTCanTagObject(cleaned)) objc_setAssociatedObject(cleaned, "vkst_resp_cleaned", @YES, OBJC_ASSOCIATION_RETAIN);
            resultObj = cleaned;
        } else {
            objc_setAssociatedObject(obj, "vkst_resp_cleaned", @YES, OBJC_ASSOCIATION_RETAIN);
        }
    }
    return resultObj;
}

static NSURLRequest *VKSTRequestFromKITResponse(id resp) {
    SEL selReq = NSSelectorFromString(@"urlRequest");
    if ([resp respondsToSelector:selReq]) {
        id r = ((id (*)(id, SEL))objc_msgSend)(resp, selReq);
        if ([r isKindOfClass:[NSURLRequest class]]) return (NSURLRequest *)r;
    }
    return nil;
}

static void VKSTSanitizeKITResponseDataIfNeeded(id resp) {
    if (!resp || objc_getAssociatedObject(resp, "vkst_data_checked")) return;
    objc_setAssociatedObject(resp, "vkst_data_checked", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSURLRequest *req = VKSTRequestFromKITResponse(resp);
    if (req.URL && !VKSTShouldFilterResponseURL(req.URL)) return;
    SEL selData = NSSelectorFromString(@"data");
    SEL selSetData = NSSelectorFromString(@"setData:");
    if (![resp respondsToSelector:selData] || ![resp respondsToSelector:selSetData]) return;
    NSData *d = ((id (*)(id, SEL))objc_msgSend)(resp, selData);
    if (![d isKindOfClass:[NSData class]] || d.length < 2) return;
    BOOL wasJSON = NO;
    NSData *cleaned = VKSTFilterResponseDataWithFlag(d, req, req.HTTPBody, &wasJSON);
    if (wasJSON) {
        objc_setAssociatedObject(resp, "vkst_json_filtered", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (cleaned && cleaned != d) {
        ((void (*)(id, SEL, NSData *))objc_msgSend)(resp, selSetData, cleaned);
    }
}

static id (*gOrigKITRespInit)(id, SEL, NSData *, NSURLRequest *, NSURLResponse *, NSError *) = NULL;
static id VKST_KITRespInit(id self, SEL _cmd, NSData *data, NSURLRequest *req, NSURLResponse *urlResp, NSError *err) {
    if (req) VKSTCaptureVKAPISessionFromRequest(req);
    BOOL wasJSON = NO;
    NSData *filtered = (!err && data.length >= 2 && (!req.URL || VKSTShouldFilterResponseURL(req.URL)))
        ? VKSTFilterResponseDataWithFlag(data, req, req.HTTPBody, &wasJSON)
        : data;
    id res = gOrigKITRespInit ? gOrigKITRespInit(self, _cmd, filtered ?: data, req, urlResp, err) : self;
    if (res) {
        objc_setAssociatedObject(res, "vkst_data_checked", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (wasJSON) objc_setAssociatedObject(res, "vkst_json_filtered", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return res;
}

static id (*gOrigKITRespToData)(id, SEL) = NULL;
static id VKST_KITRespToData(id self, SEL _cmd) {
    VKSTSanitizeKITResponseDataIfNeeded(self);
    return gOrigKITRespToData ? gOrigKITRespToData(self, _cmd) : nil;
}

static id (*gOrigKITRespToDataWithErr)(id, SEL, NSError * __autoreleasing *) = NULL;
static id VKST_KITRespToDataWithErr(id self, SEL _cmd, NSError * __autoreleasing *err) {
    VKSTSanitizeKITResponseDataIfNeeded(self);
    return gOrigKITRespToDataWithErr ? gOrigKITRespToDataWithErr(self, _cmd, err) : nil;
}

static id VKSTCallKITToJSONWithReqContext(id self, SEL _cmd, id (*origFn)(id, SEL, NSError * __autoreleasing *), NSError * __autoreleasing *err) {
    VKSTSanitizeKITResponseDataIfNeeded(self);
    BOOL jsonAlreadyDone = (objc_getAssociatedObject(self, "vkst_json_filtered") != nil);
    NSURLRequest *req = VKSTRequestFromKITResponse(self);
    NSMutableDictionary *td = [NSThread currentThread].threadDictionary;
    id prevReq = td[@"vkst_active_req"];
    id res = nil;
    @try {
        if (req) td[@"vkst_active_req"] = req;
        res = origFn ? origFn(self, _cmd, err) : nil;
    } @finally {
        if (prevReq) td[@"vkst_active_req"] = prevReq;
        else [td removeObjectForKey:@"vkst_active_req"];
    }
    if (jsonAlreadyDone) return res;
    return VKSTCleanParsedResponse(res, req);
}

static id (*gOrigKITRespToJSONObj)(id, SEL, NSError * __autoreleasing *) = NULL;
static id VKST_KITRespToJSONObj(id self, SEL _cmd, NSError * __autoreleasing *err) {
    return VKSTCallKITToJSONWithReqContext(self, _cmd, gOrigKITRespToJSONObj, err);
}

static id (*gOrigKITRespToJSONDict)(id, SEL, NSError * __autoreleasing *) = NULL;
static id VKST_KITRespToJSONDict(id self, SEL _cmd, NSError * __autoreleasing *err) {
    return VKSTCallKITToJSONWithReqContext(self, _cmd, gOrigKITRespToJSONDict, err);
}

static id (*gOrigKITRespToJSONDictOrArr)(id, SEL, NSError * __autoreleasing *) = NULL;
static id VKST_KITRespToJSONDictOrArr(id self, SEL _cmd, NSError * __autoreleasing *err) {
    return VKSTCallKITToJSONWithReqContext(self, _cmd, gOrigKITRespToJSONDictOrArr, err);
}

static id (*gOrigKITRespToJSONArr)(id, SEL, NSError * __autoreleasing *) = NULL;
static id VKST_KITRespToJSONArr(id self, SEL _cmd, NSError * __autoreleasing *err) {
    return VKSTCallKITToJSONWithReqContext(self, _cmd, gOrigKITRespToJSONArr, err);
}

static BOOL VKSTIsImportantNetTraceURL(NSURL *u) {
    if (!u) return NO;
    NSString *host = u.host.lowercaseString ?: @"";
    NSString *path = u.path.lowercaseString ?: @"";
    if ([host hasPrefix:@"queuev"] || [host hasPrefix:@"im.vk."] || [host hasPrefix:@"internal.api."] ||
        [path hasPrefix:@"/ruim"] || [path hasPrefix:@"/im"]) return YES;
    NSString *m = VKSTExtractMethod(u) ?: @"";
    return ([m hasPrefix:@"messages."] || [m hasPrefix:@"execute"] || [m hasPrefix:@"account."]);
}

static void VKSTLogNetworkStart(NSString *src, NSURLSession *sess, NSURLRequest *req) {
    if (![VKSTLogger isEnabled] || !req.URL) return;
    if (!VKSTIsImportantNetTraceURL(req.URL)) return;
    NSString *host = req.URL.host.length > 0 ? req.URL.host : @"-";
    NSString *method = VKSTExtractMethod(req.URL) ?: (req.URL.path.length > 0 ? req.URL.path : @"-");
    VKSTLog(@"NET_START", @"%@ sess=%p host=%@ m=%@ t=%.0f", src, sess, host, method, req.timeoutInterval);
}

static void VKSTLogNetworkDone(NSString *src, NSURLRequest *req, NSURLResponse *resp, NSData *data, NSError *err, double dtSec) {
    if (![VKSTLogger isEnabled]) return;
    NSURL *u = req.URL ?: resp.URL;
    NSString *host = u.host.length > 0 ? u.host : @"-";
    NSString *method = u ? (VKSTExtractMethod(u) ?: (u.path.length > 0 ? u.path : @"-")) : @"-";
    BOOL important = VKSTIsImportantNetTraceURL(u);
    if (err) {
        if ([err.domain isEqualToString:NSURLErrorDomain] && err.code == NSURLErrorCancelled && !important) return;
        VKSTLog(@"NET_ERR", @"%@ host=%@ m=%@ domain=%@ errCode=%ld dt=%.2f desc=%@", src, host, method, err.domain ?: @"-", (long)err.code, dtSec, err.localizedDescription ?: @"-");
        return;
    }
    NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
    if (code >= 400) {
        VKSTLog(@"NET_HTTP", @"%@ host=%@ m=%@ status=%ld bytes=%lu dt=%.2f", src, host, method, (long)code, (unsigned long)data.length, dtSec);
        return;
    }
    if (important || dtSec >= 2.5) {
        NSString *extra = @"";
        if (data.length > 0 && data.length <= 2048) {
            NSString *bodyStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (bodyStr.length > 0 && ([bodyStr containsString:@"\"error\""] || [bodyStr containsString:@"\"failed\""])) {
                NSString *clean = [[bodyStr stringByReplacingOccurrencesOfString:@"\n" withString:@" "] stringByReplacingOccurrencesOfString:@"\r" withString:@""];
                if (clean.length > 220) clean = [clean substringToIndex:220];
                extra = [NSString stringWithFormat:@" body=%@", clean];
            }
        }
        VKSTLog(@"NET_OK", @"%@ host=%@ m=%@ status=%ld bytes=%lu dt=%.2f%@", src, host, method, (long)code, (unsigned long)data.length, dtSec, extra);
    }
}

static void VKSTLogNetworkError(NSString *src, NSURLRequest *req, NSURLResponse *resp, NSError *err) {
    VKSTLogNetworkDone(src, req, resp, nil, err, -1.0);
}

static void (*gOrigKITClientCompleted)(id, SEL, id, NSURLRequest *, NSURLResponse *, NSData *, NSError *, double, id) = NULL;
static void VKST_KITClientCompleted(id self, SEL _cmd, id reqObj, NSURLRequest *urlReq, NSURLResponse *urlResp, NSData *data, NSError *err, double startTime, id metrics) {
    if (urlReq) VKSTCaptureVKAPISessionFromRequest(urlReq);
    if (err || urlResp || data) VKSTLogNetworkDone(@"kit", urlReq, urlResp, data, err, -1.0);
    NSData *filtered = (!err && data.length >= 2 && (!urlReq.URL || VKSTShouldFilterResponseURL(urlReq.URL)))
        ? VKSTFilterResponseData(data, urlReq, urlReq.HTTPBody)
        : data;
    if (gOrigKITClientCompleted) {
        gOrigKITClientCompleted(self, _cmd, reqObj, urlReq, urlResp, filtered ?: data, err, startTime, metrics);
    }
}

static id (*gOrigMsgPackUnpack)(id, SEL, NSData *, BOOL, BOOL, NSError * __autoreleasing *) = NULL;
static id VKST_MsgPackUnpack(id self, SEL _cmd, NSData *data, BOOL onlyStringKeys, BOOL skipEmptyLines, NSError * __autoreleasing *err) {
    id out = nil;
    NSError *localErr = nil;
    @autoreleasepool {
        id res = gOrigMsgPackUnpack ? gOrigMsgPackUnpack(self, _cmd, data, onlyStringKeys, skipEmptyLines, err ? &localErr : NULL) : nil;
        NSMutableDictionary *td = [NSThread currentThread].threadDictionary;
        if ([td[@"vkst_in_mp_unpack"] boolValue]) {
            out = res;
        } else {
            NSURLRequest *req = [td[@"vkst_active_req"] isKindOfClass:[NSURLRequest class]] ? td[@"vkst_active_req"] : nil;
            out = VKSTCleanParsedResponse(res, req);
        }
    }
    if (err) *err = localErr;
    return out;
}

static id (*gOrigMsgPackSerializerUnpack)(id, SEL, NSData *, BOOL, NSError * __autoreleasing *) = NULL;
static id VKST_MsgPackSerializerUnpack(id self, SEL _cmd, NSData *data, BOOL onlyStringKeys, NSError * __autoreleasing *err) {
    id out = nil;
    NSError *localErr = nil;
    @autoreleasepool {
        NSMutableDictionary *td = [NSThread currentThread].threadDictionary;
        id prevFlag = td[@"vkst_in_mp_unpack"];
        id res = nil;
        @try {
            td[@"vkst_in_mp_unpack"] = @YES;
            res = gOrigMsgPackSerializerUnpack ? gOrigMsgPackSerializerUnpack(self, _cmd, data, onlyStringKeys, err ? &localErr : NULL) : nil;
        } @finally {
            if (prevFlag) td[@"vkst_in_mp_unpack"] = prevFlag;
            else [td removeObjectForKey:@"vkst_in_mp_unpack"];
        }
        NSURLRequest *req = [td[@"vkst_active_req"] isKindOfClass:[NSURLRequest class]] ? td[@"vkst_active_req"] : nil;
        out = VKSTCleanParsedResponse(res, req);
    }
    if (err) *err = localErr;
    return out;
}

static NSString *VKSTMapKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls), NSStringFromSelector(sel)];
}

static IMP VKSTLookupOrigIMP(NSDictionary<NSString *, NSValue *> *map, id self, SEL _cmd) {
    if (!map || !self || !_cmd) return NULL;
    Class c = object_getClass(self);
    while (c) {
        NSValue *val = map[VKSTMapKey(c, _cmd)];
        if (val) return (IMP)val.pointerValue;
        c = class_getSuperclass(c);
    }
    return NULL;
}

static BOOL VKSTHookInstanceMethod(Class cls, SEL sel, IMP newImp, IMP *outOrig) {
    if (!cls || !sel || !newImp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP cur = method_getImplementation(m);
    if (cur == newImp) return NO;
    const char *types = method_getTypeEncoding(m);
    if (class_addMethod(cls, sel, newImp, types)) {
        if (outOrig) *outOrig = cur;
        return YES;
    }
    IMP prev = method_setImplementation(m, newImp);
    if (outOrig) *outOrig = prev;
    return YES;
}

static BOOL VKSTHookClassMethod(Class cls, SEL sel, IMP newImp, IMP *outOrig) {
    if (!cls || !sel || !newImp) return NO;
    return VKSTHookInstanceMethod(object_getClass(cls), sel, newImp, outOrig);
}

static void VKSTHookIntoMap(NSMutableDictionary<NSString *, NSValue *> *map, Class cls, SEL sel, IMP newImp) {
    if (!map || !cls || !sel || !newImp) return;
    IMP orig = NULL;
    if (VKSTHookInstanceMethod(cls, sel, newImp, &orig) && orig && orig != newImp) {
        map[VKSTMapKey(cls, sel)] = [NSValue valueWithPointer:(const void *)orig];
    }
}

static BOOL VKST_ProcessContextBlocked(id self, SEL _cmd, id data, id context) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return NO;
    }
    IMP orig = VKSTLookupOrigIMP(gOrigProcessContextMap, self, _cmd);
    if (orig) return ((BOOL (*)(id, SEL, id, id))orig)(self, _cmd, data, context);
    return NO;
}

static BOOL VKST_AdNoWhenEnabled(id self, SEL _cmd) {
    if (VKSTAdBlockEnabled()) return NO;
    IMP orig = VKSTLookupOrigIMP(gOrigNoParamBoolMap, self, _cmd);
    if (orig) return ((BOOL (*)(id, SEL))orig)(self, _cmd);
    return NO;
}

static void VKST_AdVoid0WhenEnabled(id self, SEL _cmd) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return;
    }
    IMP orig = VKSTLookupOrigIMP(gOrigVoid0Map, self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static void VKST_AdVoid1ObjWhenEnabled(id self, SEL _cmd, id arg) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return;
    }
    IMP orig = VKSTLookupOrigIMP(gOrigVoid1ObjMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
}

static void (*gOrigAudioReqAd)(id, SEL, double, id, id, id) = NULL;
static void VKST_AudioReqAd(id self, SEL _cmd, double dur, id uid, id params, id player) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return;
    }
    if (gOrigAudioReqAd) gOrigAudioReqAd(self, _cmd, dur, uid, params, player);
}

static void (*gOrigAudioBannerLoad)(id, SEL) = NULL;
static void VKST_AudioBannerLoad(id self, SEL _cmd) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        SEL selFail = NSSelectorFromString(@"onLoadFailedWithError:nativeBannerAd:");
        SEL selGetFail = NSSelectorFromString(@"onLoadFailed");
        NSError *err = [NSError errorWithDomain:@"MTRGError" code:-1 userInfo:nil];
        if ([self respondsToSelector:selFail]) {
            __weak id weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                id s = weakSelf;
                if (s) ((void (*)(id, SEL, id, id))objc_msgSend)(s, selFail, err, nil);
            });
        } else if ([self respondsToSelector:selGetFail]) {
            void (^cb)(id, id) = ((id (*)(id, SEL))objc_msgSend)(self, selGetFail);
            if (cb) {
                void (^copiedCb)(id, id) = [cb copy];
                dispatch_async(dispatch_get_main_queue(), ^{ copiedCb(err, nil); });
            }
        }
        return;
    }
    if (gOrigAudioBannerLoad) gOrigAudioBannerLoad(self, _cmd);
}

static void VKSTNotifyMTRGFailure(id self) {
    NSError *err = [NSError errorWithDomain:@"MTRGError" code:-1 userInfo:nil];
    SEL selDel = NSSelectorFromString(@"delegateOnLoadFailedWithError:");
    SEL selBanner = NSSelectorFromString(@"onLoadFailedWithError:bannerAd:");
    __weak id weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!s) return;
        if ([s respondsToSelector:selDel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(s, selDel, err);
        } else if ([s respondsToSelector:selBanner]) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(s, selBanner, err, s);
        }
    });
}

static void VKST_MTRGLoad(id self, SEL _cmd) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        VKSTNotifyMTRGFailure(self);
        return;
    }
    IMP orig = VKSTLookupOrigIMP(gOrigVoid0Map, self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static void VKST_MTRGLoadFromBid(id self, SEL _cmd, id bid) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        VKSTNotifyMTRGFailure(self);
        return;
    }
    IMP orig = VKSTLookupOrigIMP(gOrigVoid1ObjMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, bid);
}

static void VKST_MTRGLoaderLoadCompletion(id self, SEL _cmd, id completion) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        SEL selHandle = NSSelectorFromString(@"handleAd:error:completionBlock:");
        if ([self respondsToSelector:selHandle]) {
            NSError *err = [NSError errorWithDomain:@"MTRGError" code:-1 userInfo:nil];
            __weak id weakSelf = self;
            id cb = [completion copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                id s = weakSelf;
                if (s) ((void (*)(id, SEL, id, id, id))objc_msgSend)(s, selHandle, nil, err, cb);
            });
        }
        return;
    }
    IMP orig = VKSTLookupOrigIMP(gOrigVoid1ObjMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, completion);
}

static void (*gOrigYMALoadWith)(id, SEL, id, id, void (^)(id, NSError *)) = NULL;
static void VKST_YMALoadWith(id self, SEL _cmd, id config, id options, void (^completion)(id, NSError *)) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        if (completion) {
            void (^cb)(id, NSError *) = [completion copy];
            NSError *err = [NSError errorWithDomain:@"YMAError" code:-1 userInfo:nil];
            dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, err); });
        }
        return;
    }
    if (gOrigYMALoadWith) gOrigYMALoadWith(self, _cmd, config, options, completion);
}

static void (*gOrigYMALoadAdUnit)(id, SEL, id, id, id, void (^)(id, NSError *)) = NULL;
static void VKST_YMALoadAdUnit(id self, SEL _cmd, id unitId, id readyResp, id options, void (^completion)(id, NSError *)) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        if (completion) {
            void (^cb)(id, NSError *) = [completion copy];
            NSError *err = [NSError errorWithDomain:@"YMAError" code:-1 userInfo:nil];
            dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, err); });
        }
        return;
    }
    if (gOrigYMALoadAdUnit) gOrigYMALoadAdUnit(self, _cmd, unitId, readyResp, options, completion);
}

static os_unfair_lock gClipsOrigLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSValue *> *gClipsOrigIMPs = nil;

static void VKSTStoreNamedOrigIMP(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return;
    NSString *key = [NSString stringWithFormat:@"%s:%s", class_getName(cls), sel_getName(sel)];
    os_unfair_lock_lock(&gClipsOrigLock);
    if (!gClipsOrigIMPs) gClipsOrigIMPs = [[NSMutableDictionary alloc] init];
    gClipsOrigIMPs[key] = [NSValue valueWithPointer:(void *)imp];
    os_unfair_lock_unlock(&gClipsOrigLock);
}

static IMP VKSTLookupNamedOrigIMP(id self, SEL sel) {
    if (!self || !sel) return NULL;
    const char *selName = sel_getName(sel);
    IMP found = NULL;
    os_unfair_lock_lock(&gClipsOrigLock);
    for (Class c = object_getClass(self); c; c = class_getSuperclass(c)) {
        NSString *key = [NSString stringWithFormat:@"%s:%s", class_getName(c), selName];
        NSValue *v = gClipsOrigIMPs[key];
        if (v) {
            found = (IMP)[v pointerValue];
            break;
        }
    }
    os_unfair_lock_unlock(&gClipsOrigLock);
    return found;
}

static void VKSTHookNamedMethod(Class cls, SEL sel, IMP repl) {
    IMP orig = NULL;
    if (cls && sel && repl && VKSTHookInstanceMethod(cls, sel, repl, &orig) && orig) {
        VKSTStoreNamedOrigIMP(cls, sel, orig);
    }
}

static void VKSTDispatchYMAFailure(id completion) {
    __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
    if (!completion) return;
    void (^cb)(id, NSError *) = [completion copy];
    NSError *err = [NSError errorWithDomain:@"YMAError" code:-1 userInfo:nil];
    dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, err); });
}

static void VKST_YMALoad3Completion(id self, SEL _cmd, id a1, id a2, id completion) {
    if (VKSTAdBlockEnabled()) {
        VKSTDispatchYMAFailure(completion);
        return;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, a1, a2, completion);
}

static void VKST_YMALoad4Completion(id self, SEL _cmd, id a1, id a2, id a3, id completion) {
    if (VKSTAdBlockEnabled()) {
        VKSTDispatchYMAFailure(completion);
        return;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id, id, id))orig)(self, _cmd, a1, a2, a3, completion);
}

static void VKST_YMABulkLoadCompletion(id self, SEL _cmd, id req, NSUInteger count, id opts, id completion) {
    if (VKSTAdBlockEnabled()) {
        VKSTDispatchYMAFailure(completion);
        return;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, NSUInteger, id, id))orig)(self, _cmd, req, count, opts, completion);
}

static BOOL VKST_ClipsBoolDisabled(id self, SEL _cmd) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return NO;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}

static id VKST_ClipProxyParse1Obj(id self, SEL _cmd, id a1) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return nil;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    return orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, a1) : nil;
}

static id VKST_ClipProxyParse2Obj(id self, SEL _cmd, id a1, id a2) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return nil;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    return orig ? ((id (*)(id, SEL, id, id))orig)(self, _cmd, a1, a2) : nil;
}

static id VKST_ClipProxyParse3Obj(id self, SEL _cmd, id a1, id a2, id a3) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        return nil;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    return orig ? ((id (*)(id, SEL, id, id, id))orig)(self, _cmd, a1, a2, a3) : nil;
}

static void VKST_MTRGHandleInlineData(id self, SEL _cmd, id payload) {
    if (VKSTAdBlockEnabled()) {
        __atomic_fetch_add(&gBlockedAdsCount, 1, __ATOMIC_RELAXED);
        VKSTNotifyMTRGFailure(self);
        return;
    }
    IMP orig = VKSTLookupNamedOrigIMP(self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, payload);
}

static void VKSTInstallClipsAdHooks(void) {
    Class toggleCls = NSClassFromString(@"_TtC6JCMesa17MILToggleProvider");
    if (toggleCls) {
        NSArray<NSString *> *toggleSels = @[
            @"isClipsAdsSDKEnabled", @"isClipsAdsSDKVideoEnabled", @"isClipsAdsSDKStaticEnabled",
            @"isClipsAdsSDKPromoEnabled", @"isClipsAdsSDKCarouselEnabled", @"isClipsAdsSDKVideoOwnerEnabled",
            @"isClipsAdsSDKLabelEnabled", @"isClipsAdsNewDisclaimerEnabled"
        ];
        for (NSString *sn in toggleSels) {
            VKSTHookNamedMethod(toggleCls, NSSelectorFromString(sn), (IMP)VKST_ClipsBoolDisabled);
        }
    }
    Class mtrgProxyCls = NSClassFromString(@"_TtC15QHRedwoodCinder15MTRGNativeProxy");
    if (mtrgProxyCls) {
        VKSTHookNamedMethod(mtrgProxyCls, NSSelectorFromString(@"parseFeedVideoAd:"), (IMP)VKST_ClipProxyParse1Obj);
        for (NSString *sn in @[@"parseSdkToClipVideoAds:owner:", @"parseSdkToClipStaticAds:owner:", @"parseSdkToClipCarouselAds:owner:"]) {
            VKSTHookNamedMethod(mtrgProxyCls, NSSelectorFromString(sn), (IMP)VKST_ClipProxyParse2Obj);
        }
        VKSTHookNamedMethod(mtrgProxyCls, NSSelectorFromString(@"parseSdkToClipPromoAds:with:owner:"), (IMP)VKST_ClipProxyParse3Obj);
    }
    for (NSString *cn in @[@"MTRGNativeAd", @"MTRGNativeBannerAd"]) {
        Class mtrgCls = NSClassFromString(cn);
        if (mtrgCls) {
            VKSTHookNamedMethod(mtrgCls, NSSelectorFromString(@"handleData:"), (IMP)VKST_MTRGHandleInlineData);
            VKSTHookNamedMethod(mtrgCls, NSSelectorFromString(@"handleSection:"), (IMP)VKST_MTRGHandleInlineData);
        }
    }
    Class ymaNativeCls = NSClassFromString(@"YMANativeAdLoader");
    if (ymaNativeCls) {
        VKSTHookNamedMethod(ymaNativeCls, NSSelectorFromString(@"_loadAdWithAdUnitID:readyResponse:options:completion:"), (IMP)VKST_YMALoad4Completion);
    }
    Class ymaBulkCls = NSClassFromString(@"YMANativeBulkAdLoader");
    if (ymaBulkCls) {
        VKSTHookNamedMethod(ymaBulkCls, NSSelectorFromString(@"loadAdsWithRequest:adsCount:options:completion:"), (IMP)VKST_YMABulkLoadCompletion);
    }
    Class ymaSliderCls = NSClassFromString(@"YMASliderAdLoader");
    if (ymaSliderCls) {
        VKSTHookNamedMethod(ymaSliderCls, NSSelectorFromString(@"loadAdWith:options:completionHandler:"), (IMP)VKST_YMALoad3Completion);
        VKSTHookNamedMethod(ymaSliderCls, NSSelectorFromString(@"_loadAdWithAdUnitID:readyResponse:options:completion:"), (IMP)VKST_YMALoad4Completion);
        VKSTHookNamedMethod(ymaSliderCls, NSSelectorFromString(@"loadAdWithAdUnitID:readyResponse:options:completionHandler:"), (IMP)VKST_YMALoad4Completion);
    }
}

static NSDictionary<NSString *, NSValue *> *gOrigVPNSetBoolMap = nil;

static BOOL VKST_VPNReturnNO0(id self, SEL _cmd) {
    return NO;
}

static BOOL VKST_VPNReturnNO1(id self, SEL _cmd, id a1) {
    return NO;
}

static void VKST_VPNNoop0(id self, SEL _cmd) {}

static void VKST_VPNSetBoolFalse(id self, SEL _cmd, BOOL val) {
    IMP orig = VKSTLookupOrigIMP(gOrigVPNSetBoolMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, NO);
}

static BOOL VKSTIsSystemOrTweakClassName(const char *cname) {
    if (!cname) return YES;
    static const char *prefixes[] = {
        "NS", "UI", "_UI", "CF", "CA", "CG", "CI", "CL", "CM", "CN", "CT",
        "AV", "NE", "NW", "PK", "SC", "SK", "WK", "ML", "MK", "MP", "VN",
        "OS_", "RTC", "WebRTC", "VKST", "VKStealth", "__", "_NS", "_CF"
    };
    for (size_t i = 0; i < sizeof(prefixes) / sizeof(prefixes[0]); i++) {
        size_t len = strlen(prefixes[i]);
        if (strncmp(cname, prefixes[i], len) == 0) return YES;
    }
    return NO;
}

static void VKSTInstallDisableVPNChecks(void) {
    NSMutableDictionary<NSString *, NSValue *> *setBoolMut = [NSMutableDictionary dictionary];
    NSArray<NSString *> *boolZeroSels = @[
        @"isVPNEnabled", @"isVPNActive", @"isVPN", @"isVpn",
        @"vkc_isVPNEnabled", @"isUsedVPN", @"vpnEnabled", @"avoidVpn"
    ];
    NSArray<NSString *> *voidNoopSels = @[
        @"presentVPNSnackbar",
        @"showVPNSnackbarControllerWithTitle:icon:tintColor:timeout:presenter:bannerOffset:",
        @"showKBHVPNBannerIfNeededForDownloaded:",
        @"configureVPNChecker",
        @"setupKBHVPNIsActiveHandler:",
        @"setVpnTriggerShowHandler:",
        @"setOnShowVpnWarning:"
    ];
    NSArray<NSString *> *boolSetterSels = @[
        @"setIsVPNEnabled:", @"setIsVpn:", @"setVpnEnabled:"
    ];

    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);
    if (!classes) return;
    NSInteger hookedCount = 0;
    for (unsigned int i = 0; i < classCount; i++) {
        Class cls = classes[i];
        const char *cname = class_getName(cls);
        if (!cname || !strcasestr(cname, "vpn")) continue;
        if (VKSTIsSystemOrTweakClassName(cname)) continue;
        NSString *clsLower = [[NSString stringWithUTF8String:cname] lowercaseString];
        BOOL isVPNClass = ([clsLower containsString:@"vpnchecker"] ||
                           [clsLower containsString:@"vpnstate"] ||
                           [clsLower containsString:@"vpndetector"] ||
                           [clsLower containsString:@"vkcvpn"] ||
                           ([clsLower containsString:@"vpn"] &&
                            ([clsLower containsString:@"checker"] || [clsLower containsString:@"snackbar"] ||
                             [clsLower containsString:@"warning"] || [clsLower containsString:@"banner"])));
        if (isVPNClass) {
            Class targets[2] = { cls, object_getClass(cls) };
            for (int t = 0; t < 2; t++) {
                unsigned int mCount = 0;
                Method *methods = class_copyMethodList(targets[t], &mCount);
                if (!methods) continue;
                for (unsigned int j = 0; j < mCount; j++) {
                    Method m = methods[j];
                    SEL sel = method_getName(m);
                    NSString *sn = [NSStringFromSelector(sel) lowercaseString];
                    if (![sn containsString:@"vpn"]) continue;
                    if ([sn hasPrefix:@"init"] || [sn isEqualToString:@".cxx_destruct"] || [sn isEqualToString:@"dealloc"]) continue;
                    const char *enc = method_getTypeEncoding(m);
                    if (!enc) continue;
                    unsigned int nargs = method_getNumberOfArguments(m);
                    if (enc[0] == 'B' || enc[0] == 'c') {
                        if (nargs == 2) {
                            if (VKSTHookInstanceMethod(targets[t], sel, (IMP)VKST_VPNReturnNO0, NULL)) hookedCount++;
                        } else if (nargs == 3) {
                            if (VKSTHookInstanceMethod(targets[t], sel, (IMP)VKST_VPNReturnNO1, NULL)) hookedCount++;
                        }
                    } else if (enc[0] == 'v') {
                        if (([sn hasPrefix:@"setisvpn"] || [sn hasPrefix:@"setvpn"]) && nargs == 3) {
                            char *argType = method_copyArgumentType(m, 2);
                            BOOL isBoolArg = (argType && (argType[0] == 'B' || argType[0] == 'c'));
                            if (argType) free(argType);
                            if (isBoolArg) {
                                VKSTHookIntoMap(setBoolMut, targets[t], sel, (IMP)VKST_VPNSetBoolFalse);
                                hookedCount++;
                            }
                        } else if ([sn containsString:@"snackbar"] || [sn containsString:@"warning"] ||
                                   [sn containsString:@"banner"] || [sn containsString:@"present"] ||
                                   [sn containsString:@"show"] || [sn containsString:@"configure"] ||
                                   [sn containsString:@"setup"] || [sn containsString:@"check"] ||
                                   [sn containsString:@"fetch"] || [sn containsString:@"update"] ||
                                   [sn containsString:@"trigger"]) {
                            if (VKSTHookInstanceMethod(targets[t], sel, (IMP)VKST_VPNNoop0, NULL)) hookedCount++;
                        }
                    }
                }
                free(methods);
            }
        }
        for (NSString *sn in boolZeroSels) {
            SEL sel = NSSelectorFromString(sn);
            Method m = class_getInstanceMethod(cls, sel);
            if (m && method_getImplementation(m) != (IMP)VKST_VPNReturnNO0) {
                const char *enc = method_getTypeEncoding(m);
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && method_getNumberOfArguments(m) == 2) {
                    if (VKSTHookInstanceMethod(cls, sel, (IMP)VKST_VPNReturnNO0, NULL)) hookedCount++;
                }
            }
        }
        for (NSString *sn in voidNoopSels) {
            SEL sel = NSSelectorFromString(sn);
            Method m = class_getInstanceMethod(cls, sel);
            if (m && method_getImplementation(m) != (IMP)VKST_VPNNoop0) {
                const char *enc = method_getTypeEncoding(m);
                if (enc && enc[0] == 'v') {
                    if (VKSTHookInstanceMethod(cls, sel, (IMP)VKST_VPNNoop0, NULL)) hookedCount++;
                }
            }
        }
        for (NSString *sn in boolSetterSels) {
            SEL sel = NSSelectorFromString(sn);
            Method m = class_getInstanceMethod(cls, sel);
            if (m && method_getImplementation(m) != (IMP)VKST_VPNSetBoolFalse) {
                const char *enc = method_getTypeEncoding(m);
                if (enc && enc[0] == 'v' && method_getNumberOfArguments(m) == 3) {
                    char *argType = method_copyArgumentType(m, 2);
                    BOOL isBoolArg = (argType && (argType[0] == 'B' || argType[0] == 'c'));
                    if (argType) free(argType);
                    if (isBoolArg) {
                        VKSTHookIntoMap(setBoolMut, cls, sel, (IMP)VKST_VPNSetBoolFalse);
                        hookedCount++;
                    }
                }
            }
        }
    }
    free(classes);
    gOrigVPNSetBoolMap = [setBoolMut copy];
    VKSTLog(@"VPN", @"disabled vpn checks hooks=%ld", (long)hookedCount);
}

#pragma mark - Fake Dummy Task for Blocked Stealth Requests (No NSURLProtocol Needed)

@interface VKSTBlockedDataTask : NSURLSessionDataTask
@property (atomic, copy) NSURLRequest *vkst_request;
@property (atomic, strong) NSURLResponse *vkst_response;
@property (atomic, copy) void (^vkst_onResume)(void);
@property (atomic, weak) NSURLSession *vkst_session;
@property (atomic, assign) NSURLSessionTaskState vkst_state;
@property (atomic, assign) NSUInteger vkst_taskId;
@property (atomic, assign) float vkst_priority;
@property (atomic, copy) NSString *vkst_desc;
@property (atomic, strong) NSDate *vkst_earliestBeginDate;
@property (atomic, assign) int64_t vkst_expectedBytes;
@property (atomic, assign) int64_t vkst_receivedBytes;
@property (atomic, strong) NSProgress *vkst_progress;
@property (atomic, strong) NSError *vkst_error;
@end

@implementation VKSTBlockedDataTask {
    os_unfair_lock _vkst_lock;
    BOOL _vkst_didNotifyComplete;
}

- (instancetype)initWithRequest:(NSURLRequest *)req response:(NSURLResponse *)resp expectedBytes:(int64_t)expectedBytes onResume:(void (^)(void))onResume {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (self = [super init]) {
#pragma clang diagnostic pop
        static NSUInteger sNextId = 900000;
        _vkst_lock = OS_UNFAIR_LOCK_INIT;
        _vkst_taskId = __atomic_add_fetch(&sNextId, 1, __ATOMIC_RELAXED);
        _vkst_request = [req copy];
        _vkst_response = resp;
        _vkst_onResume = [onResume copy];
        _vkst_state = NSURLSessionTaskStateSuspended;
        _vkst_priority = NSURLSessionTaskPriorityDefault;
        _vkst_expectedBytes = expectedBytes;
        _vkst_receivedBytes = 0;
        _vkst_progress = [NSProgress progressWithTotalUnitCount:(expectedBytes > 0 ? expectedBytes : 1)];
    }
    return self;
}

- (NSUInteger)taskIdentifier { return _vkst_taskId; }
- (NSURLRequest *)originalRequest { return self.vkst_request; }
- (NSURLRequest *)currentRequest { return self.vkst_request; }
- (NSURLResponse *)response { return self.vkst_response; }
- (NSError *)error { return self.vkst_error; }
- (BOOL)prefersIncrementalDelivery { return YES; }
- (NSURLSessionTaskState)state {
    os_unfair_lock_lock(&_vkst_lock);
    NSURLSessionTaskState st = _vkst_state;
    os_unfair_lock_unlock(&_vkst_lock);
    return st;
}
- (float)priority { return self.vkst_priority; }
- (void)setPriority:(float)priority { self.vkst_priority = priority; }
- (NSString *)taskDescription { return self.vkst_desc; }
- (void)setTaskDescription:(NSString *)taskDescription { self.vkst_desc = [taskDescription copy]; }
- (NSDate *)earliestBeginDate { return self.vkst_earliestBeginDate; }
- (void)setEarliestBeginDate:(NSDate *)earliestBeginDate { self.vkst_earliestBeginDate = earliestBeginDate; }
- (int64_t)countOfBytesSent { return 0; }
- (int64_t)countOfBytesExpectedToSend { return 0; }
- (int64_t)countOfBytesReceived { return self.vkst_receivedBytes; }
- (int64_t)countOfBytesExpectedToReceive { return self.vkst_expectedBytes; }
- (NSProgress *)progress { return self.vkst_progress; }

- (BOOL)tryBeginDelegateCompletion {
    os_unfair_lock_lock(&_vkst_lock);
    BOOL should = !_vkst_didNotifyComplete;
    _vkst_didNotifyComplete = YES;
    os_unfair_lock_unlock(&_vkst_lock);
    return should;
}

- (void)markCompletedWithError:(NSError *)error {
    os_unfair_lock_lock(&_vkst_lock);
    if (_vkst_state != NSURLSessionTaskStateCanceling) {
        _vkst_state = NSURLSessionTaskStateCompleted;
    }
    os_unfair_lock_unlock(&_vkst_lock);
    if (error) {
        self.vkst_error = error;
    } else {
        int64_t expected = self.vkst_expectedBytes;
        self.vkst_receivedBytes = expected;
        self.vkst_progress.completedUnitCount = self.vkst_progress.totalUnitCount;
    }
}

- (void)resume {
    void (^block)(void) = nil;
    os_unfair_lock_lock(&_vkst_lock);
    if (_vkst_state == NSURLSessionTaskStateSuspended) {
        _vkst_state = NSURLSessionTaskStateRunning;
        block = _vkst_onResume;
        _vkst_onResume = nil;
    }
    os_unfair_lock_unlock(&_vkst_lock);
    if (!block) return;
    VKSTBlockedDataTask *keepSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        block();
        (void)keepSelf;
    });
}

- (void)cancel {
    BOOL shouldNotify = NO;
    NSURLSessionTaskState prevState = NSURLSessionTaskStateSuspended;
    os_unfair_lock_lock(&_vkst_lock);
    prevState = _vkst_state;
    if (_vkst_state != NSURLSessionTaskStateCompleted && _vkst_state != NSURLSessionTaskStateCanceling) {
        _vkst_state = NSURLSessionTaskStateCanceling;
        if (!_vkst_didNotifyComplete) {
            _vkst_didNotifyComplete = YES;
            shouldNotify = YES;
        }
    }
    _vkst_onResume = nil;
    os_unfair_lock_unlock(&_vkst_lock);
    VKSTLog(@"FAKE", @"cancel-called id=%lu prev=%ld notify=%d", (unsigned long)_vkst_taskId, (long)prevState, shouldNotify ? 1 : 0);
    NSError *cancelErr = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    self.vkst_error = cancelErr;
    if (shouldNotify) {
        NSURLSession *session = self.vkst_session;
        id<NSURLSessionDelegate> del = session.delegate;
        if (session && del && [del respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
            NSOperationQueue *q = session.delegateQueue ?: [NSOperationQueue mainQueue];
            VKSTBlockedDataTask *keepSelf = self;
            [q addOperationWithBlock:^{
                [keepSelf markCompletedWithError:cancelErr];
                [(id<NSURLSessionTaskDelegate>)del URLSession:session task:keepSelf didCompleteWithError:cancelErr];
            }];
        }
    }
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
    void (^cb)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
    VKSTBlockedDataTask *task = [[VKSTBlockedDataTask alloc] initWithRequest:request response:resp expectedBytes:(int64_t)payload.length onResume:nil];
    __weak VKSTBlockedDataTask *weakTask = task;
    task.vkst_onResume = ^{
        VKSTBlockedDataTask *t = weakTask;
        if (t && t.state == NSURLSessionTaskStateRunning) {
            [t markCompletedWithError:nil];
        }
        if (cb) {
            cb(payload, resp, nil);
        }
    };
    return task;
}

static NSURLSessionDataTask *VKSTCreateFakeDelegateTask(NSURLSession *session, NSURLRequest *request, BOOL emptyList) {
    NSData *payload = VKSTFakePayload(emptyList);
    NSHTTPURLResponse *resp = VKSTFakeOKResponse(request.URL, payload.length);
    VKSTBlockedDataTask *task = [[VKSTBlockedDataTask alloc] initWithRequest:request response:resp expectedBytes:(int64_t)payload.length onResume:nil];
    task.vkst_session = session;
    NSString *m = request.URL ? (VKSTExtractMethod(request.URL) ?: request.URL.path) : @"-";
    VKSTLog(@"FAKE", @"create id=%lu m=%@ del=%@", (unsigned long)task.taskIdentifier, m, session.delegate ? NSStringFromClass([session.delegate class]) : @"nil");
    __weak VKSTBlockedDataTask *weakTask = task;
    task.vkst_onResume = ^{
        VKSTBlockedDataTask *strongTask = weakTask;
        if (!strongTask || strongTask.state == NSURLSessionTaskStateCanceling) {
            VKSTLog(@"FAKE", @"skip-resume id=%lu nil=%d state=%ld m=%@", strongTask ? (unsigned long)strongTask.taskIdentifier : 0UL, strongTask == nil ? 1 : 0, strongTask ? (long)strongTask.state : -1L, m);
            return;
        }
        id<NSURLSessionDataDelegate> del = (id<NSURLSessionDataDelegate>)session.delegate;
        if (!del) {
            [strongTask markCompletedWithError:nil];
            VKSTLog(@"FAKE", @"no-del id=%lu m=%@", (unsigned long)strongTask.taskIdentifier, m);
            return;
        }
        NSOperationQueue *q = session.delegateQueue ?: [NSOperationQueue mainQueue];
        [q addOperationWithBlock:^{
            VKSTBlockedDataTask *t = strongTask;
            if (t.state == NSURLSessionTaskStateCanceling) {
                if ([t tryBeginDelegateCompletion] && [del respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
                    NSError *cancelErr = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
                    [t markCompletedWithError:cancelErr];
                    [del URLSession:session task:t didCompleteWithError:cancelErr];
                    VKSTLog(@"FAKE", @"canceled id=%lu m=%@", (unsigned long)t.taskIdentifier, m);
                }
                return;
            }
            VKSTLog(@"FAKE", @"deliver id=%lu m=%@", (unsigned long)t.taskIdentifier, m);
            if ([del respondsToSelector:@selector(URLSession:dataTask:didReceiveResponse:completionHandler:)]) {
                [del URLSession:session dataTask:t didReceiveResponse:resp completionHandler:^(NSURLSessionResponseDisposition disposition) {
                    if (disposition == NSURLSessionResponseCancel) {
                        [t cancel];
                        return;
                    }
                    if (disposition == NSURLSessionResponseAllow) {
                        if ([del respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)]) {
                            [del URLSession:session dataTask:t didReceiveData:payload];
                        }
                    }
                    [t markCompletedWithError:nil];
                    if ([t tryBeginDelegateCompletion] && [del respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
                        [del URLSession:session task:t didCompleteWithError:nil];
                    }
                    VKSTLog(@"FAKE", @"done id=%lu m=%@", (unsigned long)t.taskIdentifier, m);
                }];
            } else {
                if ([del respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)]) {
                    [del URLSession:session dataTask:t didReceiveData:payload];
                }
                [t markCompletedWithError:nil];
                if ([t tryBeginDelegateCompletion] && [del respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
                    [del URLSession:session task:t didCompleteWithError:nil];
                }
                VKSTLog(@"FAKE", @"done id=%lu m=%@", (unsigned long)t.taskIdentifier, m);
            }
        }];
    };
    return task;
}

#pragma mark - NSURLSession Swizzles (Clean, Auth-Safe)

static os_unfair_lock gNetRecoveryLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable *gTrackedURLSessions = nil;
static NSHashTable *gTrackedLongPollTasks = nil;
static CFAbsoluteTime gLastBackgroundEnterTime = 0;

static void VKSTTrackURLSession(NSURLSession *session) {
    if (!session) return;
    os_unfair_lock_lock(&gNetRecoveryLock);
    if (!gTrackedURLSessions) gTrackedURLSessions = [NSHashTable weakObjectsHashTable];
    if (![gTrackedURLSessions containsObject:session]) {
        [gTrackedURLSessions addObject:session];
    }
    os_unfair_lock_unlock(&gNetRecoveryLock);
}

static void VKSTTrackLongPollTaskIfNeeded(NSURLSessionDataTask *task, NSURL *url) {
    if (!task || !url) return;
    NSString *host = url.host.lowercaseString ?: @"";
    NSString *path = url.path.lowercaseString ?: @"";
    BOOL isLP = ([host hasPrefix:@"queuev"] || [host hasPrefix:@"im.vk."] ||
                 [path hasPrefix:@"/ruim"] || [path hasPrefix:@"/im"]);
    if (!isLP) return;
    os_unfair_lock_lock(&gNetRecoveryLock);
    if (!gTrackedLongPollTasks) gTrackedLongPollTasks = [NSHashTable weakObjectsHashTable];
    if (gTrackedLongPollTasks.count > 64) {
        NSMutableArray *done = [NSMutableArray array];
        for (NSURLSessionDataTask *t in gTrackedLongPollTasks) {
            if (t.state != NSURLSessionTaskStateRunning && t.state != NSURLSessionTaskStateSuspended) {
                [done addObject:t];
            }
        }
        for (NSURLSessionDataTask *t in done) [gTrackedLongPollTasks removeObject:t];
    }
    [gTrackedLongPollTasks addObject:task];
    os_unfair_lock_unlock(&gNetRecoveryLock);
}

static BOOL VKSTIsRawIPv4Host(NSString *host) {
    if (host.length < 7 || host.length > 15) return NO;
    NSArray<NSString *> *parts = [host componentsSeparatedByString:@"."];
    if (parts.count != 4) return NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    for (NSString *p in parts) {
        if (p.length == 0 || p.length > 3 || [p rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return NO;
        if (p.integerValue > 255) return NO;
    }
    return YES;
}

static NSURLRequest *VKSTRewriteRawIPGeoRequest(NSURLRequest *request) {
    NSURL *u = request.URL;
    if (!u || !u.host || !u.path) return request;
    if (!VKSTIsRawIPv4Host(u.host)) return request;
    if ([u.path.lowercaseString rangeOfString:@"account.getgeobyip"].location == NSNotFound) return request;
    NSURLComponents *comp = [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO];
    if (!comp) return request;
    comp.host = @"api.vk.ru";
    NSURL *newURL = comp.URL;
    if (!newURL) return request;
    NSMutableURLRequest *mreq = [request mutableCopy];
    mreq.URL = newURL;
    if ([mreq valueForHTTPHeaderField:@"Host"] != nil) {
        [mreq setValue:@"api.vk.ru" forHTTPHeaderField:@"Host"];
    }
    return mreq;
}

static void VKSTRecoverNetworkAfterBackground(void) {
    CFAbsoluteTime bgAt = gLastBackgroundEnterTime;
    if (bgAt <= 0 || (CFAbsoluteTimeGetCurrent() - bgAt) < 5.0) return;
    NSArray *sessions = nil;
    os_unfair_lock_lock(&gNetRecoveryLock);
    if (gTrackedURLSessions) sessions = [gTrackedURLSessions allObjects];
    os_unfair_lock_unlock(&gNetRecoveryLock);
    for (NSURLSession *s in sessions) {
        [s flushWithCompletionHandler:^{}];
    }
    if (sessions.count > 0) {
        VKSTLog(@"NET", @"fg recovery flushed=%lu", (unsigned long)sessions.count);
    }
}

static NSURLSessionDataTask *(*gOrigDataTaskWithReq)(id, SEL, NSURLRequest *) = NULL;
static NSURLSessionDataTask *VKST_dataTaskWithRequest(NSURLSession *self, SEL _cmd, NSURLRequest *request) {
    if (request && [NSURLProtocol propertyForKey:@"vkst_internal_music" inRequest:request] != nil) {
        return gOrigDataTaskWithReq(self, _cmd, request);
    }
    VKSTTrackURLSession(self);
    NSURLRequest *outReq = VKSTRewriteRawIPGeoRequest(request);
    if (outReq) VKSTCaptureVKAPISessionFromRequest(outReq);
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(outReq, nil, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return VKSTCreateFakeDelegateTask(self, outReq, isEmptyList);
    }
    VKSTLogNetworkStart(@"data", self, outReq);
    return gOrigDataTaskWithReq(self, _cmd, outReq);
}

static NSURLSessionDataTask *(*gOrigDataTaskWithReqCompletion)(id, SEL, NSURLRequest *, void (^)(NSData *, NSURLResponse *, NSError *)) = NULL;
static NSURLSessionDataTask *VKST_dataTaskWithRequestCompletion(
    NSURLSession *self,
    SEL _cmd,
    NSURLRequest *request,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    if (request && [NSURLProtocol propertyForKey:@"vkst_internal_music" inRequest:request] != nil) {
        return gOrigDataTaskWithReqCompletion(self, _cmd, request, completionHandler);
    }
    VKSTTrackURLSession(self);
    request = VKSTRewriteRawIPGeoRequest(request);
    if (request) VKSTCaptureVKAPISessionFromRequest(request);
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, nil, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return VKSTCreateFakeCompletionTask(request, isEmptyList, completionHandler);
    }
    BOOL shouldFilter = VKSTShouldFilterResponseURL(request.URL);
    if (completionHandler && (shouldFilter || [VKSTLogger isEnabled])) {
        VKSTLogNetworkStart(@"req", self, request);
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        NSURLRequest *rc = [request copy];
        void (^orig)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
        return gOrigDataTaskWithReqCompletion(self, _cmd, request, ^(NSData *d, NSURLResponse *r, NSError *e) {
            VKSTLogNetworkDone(@"req", rc, r, d, e, CFAbsoluteTimeGetCurrent() - t0);
            orig((shouldFilter && !e && d.length) ? VKSTFilterResponseData(d, rc, nil) : d, r, e);
        });
    }
    return gOrigDataTaskWithReqCompletion(self, _cmd, request, completionHandler);
}

static NSURLSessionDataTask *(*gOrigDataTaskWithURL)(id, SEL, NSURL *) = NULL;
static NSURLSessionDataTask *VKST_dataTaskWithURL(NSURLSession *self, SEL _cmd, NSURL *url) {
    if (url) {
        NSURLRequest *req = [NSURLRequest requestWithURL:url];
        BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
        if (VKSTShouldBlockRequest(req, nil, &isRead, &isTyping, &isEmptyList)) {
            if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
            if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
            return VKSTCreateFakeDelegateTask(self, req, isEmptyList);
        }
    }
    return gOrigDataTaskWithURL(self, _cmd, url);
}

static NSURLSessionDataTask *(*gOrigDataTaskWithURLCompletion)(id, SEL, NSURL *, void (^)(NSData *, NSURLResponse *, NSError *)) = NULL;
static NSURLSessionDataTask *VKST_dataTaskWithURLCompletion(
    NSURLSession *self,
    SEL _cmd,
    NSURL *url,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    if (url) {
        NSURLRequest *req = [NSURLRequest requestWithURL:url];
        BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
        if (VKSTShouldBlockRequest(req, nil, &isRead, &isTyping, &isEmptyList)) {
            if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
            if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
            return VKSTCreateFakeCompletionTask(req, isEmptyList, completionHandler);
        }
        BOOL shouldFilter = VKSTShouldFilterResponseURL(url);
        if (completionHandler && (shouldFilter || [VKSTLogger isEnabled])) {
            void (^orig)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
            return gOrigDataTaskWithURLCompletion(self, _cmd, url, ^(NSData *d, NSURLResponse *r, NSError *e) {
                if (e || r) VKSTLogNetworkError(@"url", req, r, e);
                orig((shouldFilter && !e && d.length) ? VKSTFilterResponseData(d, req, nil) : d, r, e);
            });
        }
    }
    return gOrigDataTaskWithURLCompletion(self, _cmd, url, completionHandler);
}

static BOOL VKSTIsImageBytes(const uint8_t *b, NSUInteger len) {
    if (!b || len < 12) return NO;
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return YES;
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return YES;
    if (b[0] == 'G' && b[1] == 'I' && b[2] == 'F' && b[3] == '8' && (b[4] == '7' || b[4] == '9') && b[5] == 'a') return YES;
    if ((b[0] == 'I' && b[1] == 'I' && b[2] == 42 && b[3] == 0) ||
        (b[0] == 'M' && b[1] == 'M' && b[2] == 0 && b[3] == 42)) return YES;
    if (b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' &&
        b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') return YES;
    if (b[4] == 'f' && b[5] == 't' && b[6] == 'y' && b[7] == 'p') {
        if ((b[8] == 'h' && b[9] == 'e' && b[10] == 'i' && (b[11] == 'c' || b[11] == 'x' || b[11] == 'f' || b[11] == 'm' || b[11] == 's')) ||
            (b[8] == 'h' && b[9] == 'e' && b[10] == 'v' && (b[11] == 'c' || b[11] == 'x')) ||
            (b[8] == 'm' && b[9] == 'i' && b[10] == 'f' && b[11] == '1') ||
            (b[8] == 'm' && b[9] == 's' && b[10] == 'f' && b[11] == '1') ||
            (b[8] == 'a' && b[9] == 'v' && b[10] == 'i' && (b[11] == 'f' || b[11] == 's'))) return YES;
    }
    return NO;
}

static BOOL VKSTIsVideoBytes(const uint8_t *b, NSUInteger len) {
    if (!b || len < 12) return NO;
    if (b[4] == 'f' && b[5] == 't' && b[6] == 'y' && b[7] == 'p') {
        if (VKSTIsImageBytes(b, len)) return NO;
        return YES;
    }
    return NO;
}

static NSDictionary *VKSTSafeContainerAnimProps(CFDictionaryRef props) {
    if (!props) return nil;
    NSDictionary *pd = (__bridge NSDictionary *)props;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (id dictKey in @[(id)kCGImagePropertyGIFDictionary, (id)kCGImagePropertyPNGDictionary]) {
        NSDictionary *sub = [pd[dictKey] isKindOfClass:[NSDictionary class]] ? pd[dictKey] : nil;
        if (!sub) continue;
        NSMutableDictionary *safeSub = [NSMutableDictionary dictionary];
        id loop = sub[@"LoopCount"];
        if (loop) safeSub[@"LoopCount"] = loop;
        id delay = sub[@"DelayTime"];
        if (delay) safeSub[@"DelayTime"] = delay;
        id udelay = sub[@"UnclampedDelayTime"];
        if (udelay) safeSub[@"UnclampedDelayTime"] = udelay;
        if (safeSub.count > 0) out[dictKey] = safeSub;
    }
    return out.count > 0 ? out : nil;
}

static NSData *VKSTStripImageMetadata(NSData *data) {
    if (!data || data.length < 16 || data.length > 50 * 1024 * 1024) return data;
    if (objc_getAssociatedObject(data, "vkst_meta_stripped")) return data;
    if (!VKSTIsImageBytes((const uint8_t *)data.bytes, data.length)) return data;

    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return data;
    size_t count = CGImageSourceGetCount(src);
    if (count == 0 || count > 600) {
        CFRelease(src);
        return data;
    }
    CFStringRef uti = CGImageSourceGetType(src);
    if (!uti) {
        CFRelease(src);
        return data;
    }

    NSNumber *orient = nil;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    if (props) {
        NSDictionary *pd = (__bridge NSDictionary *)props;
        id o = pd[(id)kCGImagePropertyOrientation];
        if (!o && [pd[(id)kCGImagePropertyTIFFDictionary] isKindOfClass:[NSDictionary class]]) {
            o = pd[(id)kCGImagePropertyTIFFDictionary][(id)kCGImagePropertyTIFFOrientation];
        }
        if ([o isKindOfClass:[NSNumber class]]) orient = (NSNumber *)o;
        CFRelease(props);
    }

    NSDictionary *containerSafeProps = nil;
    if (count > 1) {
        CFDictionaryRef rootProps = CGImageSourceCopyProperties(src, NULL);
        containerSafeProps = VKSTSafeContainerAnimProps(rootProps);
        if (rootProps) CFRelease(rootProps);
    }

    CGMutableImageMetadataRef emptyMeta = CGImageMetadataCreateMutable();
    if (emptyMeta && count == 1 && orient && orient.intValue > 1) {
        CGImageMetadataSetValueWithPath(emptyMeta, NULL, CFSTR("tiff:Orientation"), (__bridge CFTypeRef)orient.stringValue);
    }

    NSMutableData *outData = [NSMutableData dataWithCapacity:data.length];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)outData, uti, count, NULL);
    BOOL ok = NO;
    if (dst) {
        if (containerSafeProps.count > 0) {
            CGImageDestinationSetProperties(dst, (__bridge CFDictionaryRef)containerSafeProps);
        }
        if (count == 1) {
            NSMutableDictionary *opts = [NSMutableDictionary dictionaryWithObject:@NO forKey:(id)kCGImageDestinationMergeMetadata];
            if (emptyMeta) opts[(id)kCGImageDestinationMetadata] = (__bridge id)emptyMeta;
            ok = CGImageDestinationCopyImageSource(dst, src, (__bridge CFDictionaryRef)opts, NULL);
        } else {
            ok = YES;
            for (size_t idx = 0; idx < count; idx++) {
                NSMutableDictionary *frameOpts = [NSMutableDictionary dictionaryWithObject:@NO forKey:(id)kCGImageDestinationMergeMetadata];
                if (emptyMeta) frameOpts[(id)kCGImageDestinationMetadata] = (__bridge id)emptyMeta;
                CFDictionaryRef fp = CGImageSourceCopyPropertiesAtIndex(src, idx, NULL);
                NSDictionary *safeAnim = VKSTSafeContainerAnimProps(fp);
                if (fp) CFRelease(fp);
                if (safeAnim.count > 0) {
                    [frameOpts addEntriesFromDictionary:safeAnim];
                }
                CGImageDestinationAddImageFromSource(dst, src, idx, (__bridge CFDictionaryRef)frameOpts);
            }
            ok = CGImageDestinationFinalize(dst);
        }
        CFRelease(dst);
    }
    if (emptyMeta) CFRelease(emptyMeta);

    if ((!ok || outData.length == 0) && count == 1) {
        CGImageRef cgImg = CGImageSourceCreateImageAtIndex(src, 0, NULL);
        if (cgImg) {
            outData = [NSMutableData dataWithCapacity:data.length];
            CGImageDestinationRef dst2 = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)outData, uti, 1, NULL);
            if (dst2) {
                NSMutableDictionary *reOpts = [NSMutableDictionary dictionaryWithObject:@0.92 forKey:(id)kCGImageDestinationLossyCompressionQuality];
                if (orient && orient.intValue > 1) {
                    reOpts[(id)kCGImagePropertyOrientation] = orient;
                    reOpts[(id)kCGImagePropertyTIFFDictionary] = @{ (id)kCGImagePropertyTIFFOrientation: orient };
                }
                CGImageDestinationAddImage(dst2, cgImg, (__bridge CFDictionaryRef)reOpts);
                ok = CGImageDestinationFinalize(dst2);
                CFRelease(dst2);
            }
            CGImageRelease(cgImg);
        }
    }
    CFRelease(src);

    if (ok && outData.length > 0) {
        objc_setAssociatedObject(outData, "vkst_meta_stripped", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        VKSTLog(@"MEDIA", @"stripped image frames=%zu bytes %lu -> %lu", count, (unsigned long)data.length, (unsigned long)outData.length);
        return outData;
    }
    return data;
}

static NSURL *VKSTStripVideoFileAtURL(NSURL *fileURL) {
    if (!fileURL || !fileURL.isFileURL) return fileURL;
    if ([[NSThread currentThread].threadDictionary[@"vkst_in_meta_export"] boolValue]) return fileURL;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:fileURL.path]) return fileURL;
    BOOL onMain = [NSThread isMainThread];
    if (onMain) {
        NSDictionary *inAttrs = [fm attributesOfItemAtPath:fileURL.path error:nil];
        unsigned long long inSz = [inAttrs[NSFileSize] unsignedLongLongValue];
        if (inSz > 30ULL * 1024ULL * 1024ULL) return fileURL;
    }

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:fileURL options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @NO}];
    AVAssetExportSession *session = [AVAssetExportSession exportSessionWithAsset:asset presetName:AVAssetExportPresetPassthrough];
    if (!session) return fileURL;

    NSString *ext = fileURL.pathExtension.lowercaseString;
    AVFileType outType = nil;
    if ([ext isEqualToString:@"mov"] && [session.supportedFileTypes containsObject:AVFileTypeQuickTimeMovie]) {
        outType = AVFileTypeQuickTimeMovie;
    } else if ([session.supportedFileTypes containsObject:AVFileTypeMPEG4]) {
        outType = AVFileTypeMPEG4;
        ext = @"mp4";
    } else {
        outType = session.supportedFileTypes.firstObject;
        if (ext.length == 0) ext = @"mp4";
    }
    if (!outType) return fileURL;

    NSURL *tmpURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"vkst_clean_%@.%@", [NSUUID UUID].UUIDString, ext]]];
    [fm removeItemAtURL:tmpURL error:nil];

    session.outputURL = tmpURL;
    session.outputFileType = outType;
    session.metadata = @[];
    session.metadataItemFilter = [AVMetadataItemFilter metadataItemFilterForSharing];
    session.shouldOptimizeForNetworkUse = YES;

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSMutableDictionary *td = [NSThread currentThread].threadDictionary;
    @try {
        td[@"vkst_in_meta_export"] = @YES;
        [session exportAsynchronouslyWithCompletionHandler:^{
            dispatch_semaphore_signal(sem);
        }];
    } @finally {
        [td removeObjectForKey:@"vkst_in_meta_export"];
    }

    int64_t waitSecs = onMain ? 2 : 15;
    long waitRes = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitSecs * NSEC_PER_SEC)));
    if (waitRes != 0) {
        [session cancelExport];
    } else if (session.status == AVAssetExportSessionStatusCompleted) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:tmpURL.path error:nil];
        unsigned long long outSz = [attrs[NSFileSize] unsignedLongLongValue];
        if (outSz > 0) {
            VKSTLog(@"MEDIA", @"stripped video bytes=%llu", outSz);
            return tmpURL;
        }
    }
    [fm removeItemAtURL:tmpURL error:nil];
    return fileURL;
}

static NSData *VKSTStripVideoData(NSData *data, NSString *fileName) {
    if (!data || data.length < 32 || data.length > 100 * 1024 * 1024) return data;
    if ([NSThread isMainThread] && data.length > 30 * 1024 * 1024) return data;
    if (objc_getAssociatedObject(data, "vkst_meta_stripped")) return data;
    if (!VKSTIsVideoBytes((const uint8_t *)data.bytes, data.length)) return data;

    NSString *ext = fileName.pathExtension.lowercaseString;
    if (ext.length == 0) ext = @"mp4";
    NSURL *inURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"vkst_in_%@.%@", [NSUUID UUID].UUIDString, ext]]];
    if (![data writeToURL:inURL atomically:NO]) return data;
    NSURL *outURL = VKSTStripVideoFileAtURL(inURL);
    NSData *res = data;
    if (outURL && ![outURL isEqual:inURL]) {
        NSData *cleaned = [NSData dataWithContentsOfURL:outURL];
        if (cleaned.length > 0) {
            objc_setAssociatedObject(cleaned, "vkst_meta_stripped", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            res = cleaned;
        }
        [[NSFileManager defaultManager] removeItemAtURL:outURL error:nil];
    }
    [[NSFileManager defaultManager] removeItemAtURL:inURL error:nil];
    return res;
}

static NSData *VKSTStripMediaDataIfNeeded(NSData *data, NSString *mimeType, NSString *fileName) {
    if (!VKSTStripMetadataEnabled() || !data || data.length < 16) return data;
    if (objc_getAssociatedObject(data, "vkst_meta_stripped")) return data;
    NSString *mt = mimeType.lowercaseString ?: @"";
    const uint8_t *b = (const uint8_t *)data.bytes;
    if ([mt hasPrefix:@"image/"] || VKSTIsImageBytes(b, data.length)) {
        return VKSTStripImageMetadata(data);
    }
    if ([mt hasPrefix:@"video/"] || VKSTIsVideoBytes(b, data.length)) {
        return VKSTStripVideoData(data, fileName);
    }
    return data;
}

static NSURL *VKSTStripMediaFileIfNeeded(NSURL *fileURL) {
    if (!VKSTStripMetadataEnabled() || !fileURL || !fileURL.isFileURL) return fileURL;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingFromURL:fileURL error:nil];
    if (!fh) return fileURL;
    NSData *hdr = [fh readDataOfLength:16];
    [fh closeFile];
    if (hdr.length < 12) return fileURL;
    const uint8_t *b = (const uint8_t *)hdr.bytes;
    if (VKSTIsImageBytes(b, hdr.length)) {
        NSData *raw = [NSData dataWithContentsOfURL:fileURL];
        NSData *cleaned = VKSTStripImageMetadata(raw);
        if (cleaned && cleaned != raw && cleaned.length > 0) {
            NSString *ext = fileURL.pathExtension.length > 0 ? fileURL.pathExtension : @"jpg";
            NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"vkst_img_%@.%@", [NSUUID UUID].UUIDString, ext]]];
            if ([cleaned writeToURL:tmp atomically:YES]) return tmp;
        }
        return fileURL;
    }
    if (VKSTIsVideoBytes(b, hdr.length)) {
        return VKSTStripVideoFileAtURL(fileURL);
    }
    return fileURL;
}

static NSURLRequest *VKSTRequestWithUpdatedLength(NSURLRequest *req, NSUInteger newLen) {
    if (!req) return req;
    if ([req valueForHTTPHeaderField:@"Content-Length"] == nil) return req;
    NSMutableURLRequest *mreq = [req mutableCopy];
    [mreq setValue:[NSString stringWithFormat:@"%lu", (unsigned long)newLen] forHTTPHeaderField:@"Content-Length"];
    return mreq;
}

static void (*gOrigKITMultipartAddFileData)(id, SEL, NSData *, NSString *, NSString *, NSString *) = NULL;
static void VKST_KITMultipartAddFileData(id self, SEL _cmd, NSData *data, NSString *name, NSString *fileName, NSString *mimeType) {
    NSData *outData = VKSTStripMediaDataIfNeeded(data, mimeType, fileName);
    if (gOrigKITMultipartAddFileData) gOrigKITMultipartAddFileData(self, _cmd, outData, name, fileName, mimeType);
}

static id (*gOrigKITMultipartFileDataInit)(id, SEL, NSString *, NSString *, NSString *, NSData *) = NULL;
static id VKST_KITMultipartFileDataInit(id self, SEL _cmd, NSString *name, NSString *fileName, NSString *mimeType, NSData *data) {
    NSData *outData = VKSTStripMediaDataIfNeeded(data, mimeType, fileName);
    return gOrigKITMultipartFileDataInit ? gOrigKITMultipartFileDataInit(self, _cmd, name, fileName, mimeType, outData) : nil;
}

static void (*gOrigKITMultipartAddFileURL)(id, SEL, NSURL *, NSString *, NSString *, NSString *) = NULL;
static void VKST_KITMultipartAddFileURL(id self, SEL _cmd, NSURL *fileURL, NSString *name, NSString *fileName, NSString *mimeType) {
    NSURL *outURL = VKSTStripMediaFileIfNeeded(fileURL);
    if (gOrigKITMultipartAddFileURL) gOrigKITMultipartAddFileURL(self, _cmd, outURL, name, fileName, mimeType);
}

static BOOL (*gOrigKITMultipartAddFileURLErr)(id, SEL, NSURL *, NSString *, NSString *, NSString *, NSError * __autoreleasing *) = NULL;
static BOOL VKST_KITMultipartAddFileURLErr(id self, SEL _cmd, NSURL *fileURL, NSString *name, NSString *fileName, NSString *mimeType, NSError * __autoreleasing *error) {
    NSURL *outURL = VKSTStripMediaFileIfNeeded(fileURL);
    return gOrigKITMultipartAddFileURLErr ? gOrigKITMultipartAddFileURLErr(self, _cmd, outURL, name, fileName, mimeType, error) : NO;
}

static void (*gOrigAVExportAsync)(id, SEL, void (^)(void)) = NULL;
static void VKST_AVExportAsync(AVAssetExportSession *self, SEL _cmd, void (^handler)(void)) {
    if (VKSTStripMetadataEnabled() && ![[NSThread currentThread].threadDictionary[@"vkst_in_meta_export"] boolValue]) {
        self.metadata = @[];
        self.metadataItemFilter = [AVMetadataItemFilter metadataItemFilterForSharing];
    }
    if (gOrigAVExportAsync) gOrigAVExportAsync(self, _cmd, handler);
}

static void (*gOrigBMExportAsync)(id, SEL, void (^)(void)) = NULL;
static void VKST_BMExportAsync(id self, SEL _cmd, void (^handler)(void)) {
    if (VKSTStripMetadataEnabled()) {
        SEL selSetMeta = NSSelectorFromString(@"setMetadata:");
        if ([self respondsToSelector:selSetMeta]) ((void (*)(id, SEL, id))objc_msgSend)(self, selSetMeta, @[]);
        SEL selFilter = NSSelectorFromString(@"setMetadataItemFilter:");
        if ([self respondsToSelector:selFilter]) ((void (*)(id, SEL, id))objc_msgSend)(self, selFilter, [AVMetadataItemFilter metadataItemFilterForSharing]);
    }
    if (gOrigBMExportAsync) gOrigBMExportAsync(self, _cmd, handler);
}

static void (*gOrigSDExportAsync)(id, SEL, void (^)(void)) = NULL;
static void VKST_SDExportAsync(id self, SEL _cmd, void (^handler)(void)) {
    if (VKSTStripMetadataEnabled()) {
        SEL selSetMeta = NSSelectorFromString(@"setMetadata:");
        if ([self respondsToSelector:selSetMeta]) ((void (*)(id, SEL, id))objc_msgSend)(self, selSetMeta, @[]);
        SEL selFilter = NSSelectorFromString(@"setMetadataItemFilter:");
        if ([self respondsToSelector:selFilter]) ((void (*)(id, SEL, id))objc_msgSend)(self, selFilter, [AVMetadataItemFilter metadataItemFilterForSharing]);
    }
    if (gOrigSDExportAsync) gOrigSDExportAsync(self, _cmd, handler);
}

static void (*gOrigAVWriterSetMeta)(id, SEL, NSArray *) = NULL;
static void VKST_AVWriterSetMeta(AVAssetWriter *self, SEL _cmd, NSArray *metadata) {
    if (gOrigAVWriterSetMeta) gOrigAVWriterSetMeta(self, _cmd, VKSTStripMetadataEnabled() ? @[] : metadata);
}

static BOOL (*gOrigAVWriterStart)(id, SEL) = NULL;
static BOOL VKST_AVWriterStart(AVAssetWriter *self, SEL _cmd) {
    if (VKSTStripMetadataEnabled() && gOrigAVWriterSetMeta) gOrigAVWriterSetMeta(self, @selector(setMetadata:), @[]);
    return gOrigAVWriterStart ? gOrigAVWriterStart(self, _cmd) : NO;
}

static void (*gOrigAVWriterInputSetMeta)(id, SEL, NSArray *) = NULL;
static void VKST_AVWriterInputSetMeta(AVAssetWriterInput *self, SEL _cmd, NSArray *metadata) {
    if (gOrigAVWriterInputSetMeta) gOrigAVWriterInputSetMeta(self, _cmd, VKSTStripMetadataEnabled() ? @[] : metadata);
}

static BOOL VKSTShouldSkipChunkedContentRange(NSURLRequest *request) {
    NSString *cr = [[request valueForHTTPHeaderField:@"Content-Range"] lowercaseString];
    if (cr.length == 0) return NO;
    if (![cr hasPrefix:@"bytes "]) return YES;
    NSString *rest = [cr substringFromIndex:6];
    NSRange dash = [rest rangeOfString:@"-"];
    NSRange slash = [rest rangeOfString:@"/"];
    if (dash.location == NSNotFound || slash.location == NSNotFound || dash.location > slash.location) return YES;
    long long start = [[rest substringToIndex:dash.location] longLongValue];
    long long end = [[rest substringWithRange:NSMakeRange(dash.location + 1, slash.location - dash.location - 1)] longLongValue];
    long long total = [[rest substringFromIndex:slash.location + 1] longLongValue];
    if (start == 0 && total > 0 && (end + 1 == total)) return NO;
    return YES;
}

static NSString *VKSTExtractMultipartBoundary(NSString *contentType) {
    if (contentType.length == 0) return nil;
    if ([contentType rangeOfString:@"multipart/form-data" options:NSCaseInsensitiveSearch].location == NSNotFound) return nil;
    NSRange r = [contentType rangeOfString:@"boundary=" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) return nil;
    NSString *rest = [[contentType substringFromIndex:NSMaxRange(r)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSRange semi = [rest rangeOfString:@";"];
    if (semi.location != NSNotFound) rest = [rest substringToIndex:semi.location];
    rest = [rest stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (rest.length >= 2 && [rest hasPrefix:@"\""] && [rest hasSuffix:@"\""]) {
        rest = [rest substringWithRange:NSMakeRange(1, rest.length - 2)];
    }
    return rest.length > 0 ? rest : nil;
}

static NSData *VKSTStripMultipartBodyIfNeeded(NSData *bodyData, NSString *boundary) {
    if (!bodyData || bodyData.length < 32 || boundary.length == 0) return bodyData;
    NSData *delim = [[@"--" stringByAppendingString:boundary] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *hdrEnd = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
    if (!delim || delim.length == 0) return bodyData;

    NSMutableData *out = nil;
    NSUInteger cursor = 0;
    NSUInteger len = bodyData.length;
    while (cursor < len) {
        NSRange bRange = [bodyData rangeOfData:delim options:0 range:NSMakeRange(cursor, len - cursor)];
        if (bRange.location == NSNotFound) {
            if (out) [out appendData:[bodyData subdataWithRange:NSMakeRange(cursor, len - cursor)]];
            break;
        }
        NSUInteger afterBoundary = NSMaxRange(bRange);
        if (afterBoundary + 2 <= len) {
            const uint8_t *bytes = (const uint8_t *)bodyData.bytes;
            if (bytes[afterBoundary] == '-' && bytes[afterBoundary + 1] == '-') {
                if (out) [out appendData:[bodyData subdataWithRange:NSMakeRange(cursor, len - cursor)]];
                break;
            }
        }
        NSRange hEnd = [bodyData rangeOfData:hdrEnd options:0 range:NSMakeRange(afterBoundary, len - afterBoundary)];
        if (hEnd.location == NSNotFound) {
            if (out) [out appendData:[bodyData subdataWithRange:NSMakeRange(cursor, len - cursor)]];
            break;
        }
        NSUInteger partStart = NSMaxRange(hEnd);
        NSRange nextBoundary = [bodyData rangeOfData:delim options:0 range:NSMakeRange(partStart, len - partStart)];
        if (nextBoundary.location == NSNotFound) {
            if (out) [out appendData:[bodyData subdataWithRange:NSMakeRange(cursor, len - cursor)]];
            break;
        }
        NSUInteger partEnd = nextBoundary.location;
        if (partEnd >= partStart + 2) {
            const uint8_t *bytes = (const uint8_t *)bodyData.bytes;
            if (bytes[partEnd - 2] == '\r' && bytes[partEnd - 1] == '\n') partEnd -= 2;
        }
        NSUInteger partLen = partEnd > partStart ? (partEnd - partStart) : 0;
        NSData *cleanedPart = nil;
        if (partLen >= 16) {
            NSData *rawPart = [bodyData subdataWithRange:NSMakeRange(partStart, partLen)];
            NSString *partHdr = [[NSString alloc] initWithData:[bodyData subdataWithRange:NSMakeRange(afterBoundary, hEnd.location - afterBoundary)] encoding:NSUTF8StringEncoding] ?: @"";
            NSString *partCT = nil;
            NSRange ctR = [partHdr rangeOfString:@"Content-Type:" options:NSCaseInsensitiveSearch];
            if (ctR.location != NSNotFound) {
                NSRange eol = [partHdr rangeOfString:@"\n" options:0 range:NSMakeRange(NSMaxRange(ctR), partHdr.length - NSMaxRange(ctR))];
                NSUInteger end = (eol.location != NSNotFound) ? eol.location : partHdr.length;
                partCT = [[partHdr substringWithRange:NSMakeRange(NSMaxRange(ctR), end - NSMaxRange(ctR))] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
            NSData *candidate = VKSTStripMediaDataIfNeeded(rawPart, partCT, nil);
            if (candidate && candidate != rawPart && candidate.length > 0) {
                cleanedPart = candidate;
            }
        }
        if (cleanedPart) {
            if (!out) {
                out = [NSMutableData dataWithCapacity:len];
                if (partStart > 0) [out appendData:[bodyData subdataWithRange:NSMakeRange(0, partStart)]];
            } else {
                if (partStart > cursor) [out appendData:[bodyData subdataWithRange:NSMakeRange(cursor, partStart - cursor)]];
            }
            [out appendData:cleanedPart];
            if (partEnd < nextBoundary.location) {
                [out appendData:[bodyData subdataWithRange:NSMakeRange(partEnd, nextBoundary.location - partEnd)]];
            }
        } else if (out) {
            [out appendData:[bodyData subdataWithRange:NSMakeRange(cursor, nextBoundary.location - cursor)]];
        }
        cursor = nextBoundary.location;
    }
    return out ?: bodyData;
}

static NSData *VKSTStripUploadBodyIfNeeded(NSData *bodyData, NSURLRequest *request) {
    if (!VKSTStripMetadataEnabled() || !bodyData || bodyData.length < 16 || VKSTShouldSkipChunkedContentRange(request)) return bodyData;
    NSString *ct = [request valueForHTTPHeaderField:@"Content-Type"] ?: @"";
    NSString *boundary = VKSTExtractMultipartBoundary(ct);
    if (boundary.length > 0) {
        return VKSTStripMultipartBodyIfNeeded(bodyData, boundary);
    }
    return VKSTStripMediaDataIfNeeded(bodyData, ct, nil);
}

static NSURLSessionUploadTask *(*gOrigUploadTaskWithReqData)(id, SEL, NSURLRequest *, NSData *) = NULL;
static NSURLSessionUploadTask *VKST_uploadTaskWithRequestFromData(NSURLSession *self, SEL _cmd, NSURLRequest *request, NSData *bodyData) {
    VKSTTrackURLSession(self);
    request = VKSTRewriteRawIPGeoRequest(request);
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, bodyData, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return (NSURLSessionUploadTask *)VKSTCreateFakeDelegateTask(self, request, isEmptyList);
    }
    NSURLRequest *outReq = request;
    NSData *outBody = bodyData;
    NSData *cleaned = VKSTStripUploadBodyIfNeeded(bodyData, request);
    if (cleaned && cleaned != bodyData) {
        outBody = cleaned;
        outReq = VKSTRequestWithUpdatedLength(request, cleaned.length);
    }
    VKSTLogNetworkStart(@"up", self, outReq);
    return gOrigUploadTaskWithReqData(self, _cmd, outReq, outBody);
}

static NSURLSessionUploadTask *(*gOrigUploadTaskWithReqDataCompletion)(id, SEL, NSURLRequest *, NSData *, void (^)(NSData *, NSURLResponse *, NSError *)) = NULL;
static NSURLSessionUploadTask *VKST_uploadTaskWithRequestFromDataCompletion(
    NSURLSession *self,
    SEL _cmd,
    NSURLRequest *request,
    NSData *bodyData,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    VKSTTrackURLSession(self);
    request = VKSTRewriteRawIPGeoRequest(request);
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, bodyData, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return (NSURLSessionUploadTask *)VKSTCreateFakeCompletionTask(request, isEmptyList, completionHandler);
    }
    NSURLRequest *outReq = request;
    NSData *outBody = bodyData;
    NSData *cleaned = VKSTStripUploadBodyIfNeeded(bodyData, request);
    if (cleaned && cleaned != bodyData) {
        outBody = cleaned;
        outReq = VKSTRequestWithUpdatedLength(request, cleaned.length);
    }
    BOOL shouldFilter = VKSTShouldFilterResponseURL(outReq.URL);
    if (completionHandler && (shouldFilter || [VKSTLogger isEnabled])) {
        VKSTLogNetworkStart(@"upCb", self, outReq);
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        NSURLRequest *rc = [outReq copy];
        NSData *bc = [outBody copy];
        void (^orig)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
        return gOrigUploadTaskWithReqDataCompletion(self, _cmd, outReq, outBody, ^(NSData *d, NSURLResponse *r, NSError *e) {
            VKSTLogNetworkDone(@"upData", rc, r, d, e, CFAbsoluteTimeGetCurrent() - t0);
            orig((shouldFilter && !e && d.length) ? VKSTFilterResponseData(d, rc, bc) : d, r, e);
        });
    }
    return gOrigUploadTaskWithReqDataCompletion(self, _cmd, outReq, outBody, completionHandler);
}

static NSURLSessionUploadTask *(*gOrigUploadTaskWithReqFile)(id, SEL, NSURLRequest *, NSURL *) = NULL;
static NSURLSessionUploadTask *VKST_uploadTaskWithRequestFromFile(NSURLSession *self, SEL _cmd, NSURLRequest *request, NSURL *fileURL) {
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, nil, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return (NSURLSessionUploadTask *)VKSTCreateFakeDelegateTask(self, request, isEmptyList);
    }
    NSURLRequest *outReq = request;
    NSURL *outURL = fileURL;
    if (VKSTStripMetadataEnabled() && fileURL.isFileURL && !VKSTShouldSkipChunkedContentRange(request)) {
        NSURL *cleaned = VKSTStripMediaFileIfNeeded(fileURL);
        if (cleaned && ![cleaned isEqual:fileURL]) {
            outURL = cleaned;
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:cleaned.path error:nil];
            NSUInteger sz = (NSUInteger)[attrs[NSFileSize] unsignedLongLongValue];
            if (sz > 0) outReq = VKSTRequestWithUpdatedLength(request, sz);
        }
    }
    return gOrigUploadTaskWithReqFile(self, _cmd, outReq, outURL);
}

static NSURLSessionUploadTask *(*gOrigUploadTaskWithReqFileCompletion)(id, SEL, NSURLRequest *, NSURL *, void (^)(NSData *, NSURLResponse *, NSError *)) = NULL;
static NSURLSessionUploadTask *VKST_uploadTaskWithRequestFromFileCompletion(
    NSURLSession *self,
    SEL _cmd,
    NSURLRequest *request,
    NSURL *fileURL,
    void (^completionHandler)(NSData *, NSURLResponse *, NSError *)
) {
    BOOL isRead = NO, isTyping = NO, isEmptyList = NO;
    if (VKSTShouldBlockRequest(request, nil, &isRead, &isTyping, &isEmptyList)) {
        if (isRead) __atomic_fetch_add(&gBlockedReadCount, 1, __ATOMIC_RELAXED);
        if (isTyping) __atomic_fetch_add(&gBlockedTypingCount, 1, __ATOMIC_RELAXED);
        return (NSURLSessionUploadTask *)VKSTCreateFakeCompletionTask(request, isEmptyList, completionHandler);
    }
    NSURLRequest *outReq = request;
    NSURL *outURL = fileURL;
    if (VKSTStripMetadataEnabled() && fileURL.isFileURL && !VKSTShouldSkipChunkedContentRange(request)) {
        NSURL *cleaned = VKSTStripMediaFileIfNeeded(fileURL);
        if (cleaned && ![cleaned isEqual:fileURL]) {
            outURL = cleaned;
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:cleaned.path error:nil];
            NSUInteger sz = (NSUInteger)[attrs[NSFileSize] unsignedLongLongValue];
            if (sz > 0) outReq = VKSTRequestWithUpdatedLength(request, sz);
        }
    }
    BOOL shouldFilter = VKSTShouldFilterResponseURL(outReq.URL);
    if (completionHandler && (shouldFilter || [VKSTLogger isEnabled])) {
        NSURLRequest *rc = [outReq copy];
        void (^orig)(NSData *, NSURLResponse *, NSError *) = [completionHandler copy];
        return gOrigUploadTaskWithReqFileCompletion(self, _cmd, outReq, outURL, ^(NSData *d, NSURLResponse *r, NSError *e) {
            if (e || r) VKSTLogNetworkError(@"upFile", rc, r, e);
            orig((shouldFilter && !e && d.length) ? VKSTFilterResponseData(d, rc, nil) : d, r, e);
        });
    }
    return gOrigUploadTaskWithReqFileCompletion(self, _cmd, outReq, outURL, completionHandler);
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
static void (*gOrigMainSetItemsAnimated)(id, SEL, NSArray *, BOOL) = NULL;
static void (*gOrigMainSetItems)(id, SEL, NSArray *) = NULL;
static NSUInteger (*gOrigVAMaxItems)(id, SEL) = NULL;
static void (*gOrigDSUIItemHandleLongPress)(id, SEL, id) = NULL;

static Class gStockInnerItemClass = Nil;

static void VKSTRegisterDockTap(void);
static void VKSTHandleDockLongPress(void);
static void VKSTAttachDockTapIfNeeded(void);

static void VKSTRecordStockNewTabItems(NSArray *items) {
    if (![items isKindOfClass:[NSArray class]] || items.count < 2) return;
    SEL selCtrl = NSSelectorFromString(@"controller");
    SEL selInner = NSSelectorFromString(@"item");
    SEL selTitle = NSSelectorFromString(@"title");
    for (id it in items) {
        if (!it) continue;
        if (!gStockTabItemClass) gStockTabItemClass = [it class];
        if ([it respondsToSelector:selCtrl]) {
            gStockItemsRequireController = YES;
        }
        if (!gStockInnerItemClass && [it respondsToSelector:selInner]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(it, selInner);
            if (inner) gStockInnerItemClass = [inner class];
        }
    }
    if (!gStockNewTabItemsByKey) gStockNewTabItemsByKey = [NSMutableDictionary dictionary];
    if (!gCatalogTitlesByKey) gCatalogTitlesByKey = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *stockKeys = [NSMutableArray arrayWithCapacity:items.count];
    for (id item in items) {
        if (!item) continue;
        NSString *key = VKSTKeyForNewTabBarItem(item);
        if (key.length == 0) continue;
        if (![stockKeys containsObject:key]) {
            [stockKeys addObject:key];
        }
        gStockNewTabItemsByKey[key] = item;
        id titleHolder = nil;
        if ([item respondsToSelector:selTitle]) {
            titleHolder = ((id (*)(id, SEL))objc_msgSend)(item, selTitle);
        } else if ([item respondsToSelector:selInner]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(item, selInner);
            if ([inner respondsToSelector:selTitle]) {
                titleHolder = ((id (*)(id, SEL))objc_msgSend)(inner, selTitle);
            }
        }
        if ([titleHolder isKindOfClass:[NSString class]] && [(NSString *)titleHolder length] > 0) {
            gCatalogTitlesByKey[key] = (NSString *)titleHolder;
        }
    }
    if (stockKeys.count >= 2) {
        gStockActiveTabKeys = [stockKeys copy];
    }
    VKSTRebuildCatalogTabKeys();
    VKSTLog(@"TABS", @"stock items=[%@] cls=%@ inner=%@ reqCtrl=%d",
            [gStockActiveTabKeys componentsJoinedByString:@","],
            gStockTabItemClass ? NSStringFromClass(gStockTabItemClass) : @"nil",
            gStockInnerItemClass ? NSStringFromClass(gStockInnerItemClass) : @"nil",
            gStockItemsRequireController ? 1 : 0);
}

static id VKSTTryBuildMainTabItem(id host, SEL mapSel, id rawItem, SEL selCtrl, NSInteger *outStage, BOOL *outIsStub) {
    if (!host || !mapSel || !rawItem || ![host respondsToSelector:mapSel]) {
        if (outStage) *outStage = 1;
        return nil;
    }
    @try {
        id built = ((id (*)(id, SEL, id))objc_msgSend)(host, mapSel, rawItem);
        if (!built) {
            if (outStage) *outStage = 2;
            return nil;
        }
        if (outIsStub && [built respondsToSelector:NSSelectorFromString(@"isStub")]) {
            *outIsStub = ((BOOL (*)(id, SEL))objc_msgSend)(built, NSSelectorFromString(@"isStub"));
        }
        if ([built respondsToSelector:selCtrl]) {
            id vc = ((id (*)(id, SEL))objc_msgSend)(built, selCtrl);
            if ([vc isKindOfClass:[UIViewController class]] || [vc respondsToSelector:@selector(root)]) {
                if (outStage) *outStage = 0;
                return built;
            }
            if (outStage) *outStage = 3;
            return nil;
        }
        if (outStage) *outStage = 4;
    } @catch (NSException *e) {
        if (outStage) *outStage = 5;
        VKSTLog(@"TABS", @"build exception=%@", e.reason ?: @"-");
    }
    return nil;
}

static NSInteger VKSTItemTypeForKey(NSString *key) {
    if ([key isEqualToString:@"home"]) return 0;
    if ([key isEqualToString:@"hub"]) return 1;
    if ([key isEqualToString:@"messages"]) return 2;
    if ([key isEqualToString:@"clips"]) return 3;
    if ([key isEqualToString:@"video"]) return 4;
    if ([key isEqualToString:@"friends"]) return 5;
    if ([key isEqualToString:@"groups"]) return 6;
    if ([key isEqualToString:@"music"]) return 7;
    if ([key isEqualToString:@"profile"]) return 8;
    if ([key isEqualToString:@"overview"]) return 10;
    return -1;
}

static id VKSTCreateBuiltTabItemForKey(id host, NSString *key) {
    if (key.length == 0) return nil;
    SEL selCtrl = NSSelectorFromString(@"controller");
    if (gStockItemsRequireController) {
        if (!host) return nil;
        NSInteger stage = -1;
        BOOL isStub = NO;
        BOOL preferClassic = (gStockInnerItemClass && [NSStringFromClass(gStockInnerItemClass) isEqualToString:@"TabBarItem"]);
        id innerObj = nil;
        if (preferClassic) {
            SEL selClassicMap = NSSelectorFromString(@"item:");
            id rawTabItem = VKSTCreateClassicTabBarItemForKey(key);
            innerObj = rawTabItem;
            id built = VKSTTryBuildMainTabItem(host, selClassicMap, rawTabItem, selCtrl, &stage, &isStub);
            if (built) return built;
        } else {
            SEL selNewMap = NSSelectorFromString(@"bbMqO5la3m1obXBMWpUpziD9pkBRli7g:");
            id newItem = VKSTCreateNewTabBarItemForKey(key);
            innerObj = newItem;
            id built = VKSTTryBuildMainTabItem(host, selNewMap, newItem, selCtrl, &stage, &isStub);
            if (built) return built;
            NSInteger t = VKSTItemTypeForKey(key);
            Class ncls = NSClassFromString(@"NewTabBarItem");
            if (t >= 0 && ncls && [ncls instancesRespondToSelector:@selector(initWithItemType:)]) {
                id altItem = ((id (*)(id, SEL, NSInteger))objc_msgSend)([ncls alloc], @selector(initWithItemType:), t);
                if (!innerObj) innerObj = altItem;
                built = VKSTTryBuildMainTabItem(host, selNewMap, altItem, selCtrl, &stage, &isStub);
                if (built) return built;
            }
        }
        Class mainItemCls = gStockTabItemClass ?: NSClassFromString(@"MainTabBarItem");
        SEL selWith = NSSelectorFromString(@"withItem:controller:");
        if (mainItemCls && innerObj && [mainItemCls respondsToSelector:selWith]) {
            NSDictionary<NSString *, NSArray<NSString *> *> *propMap = @{
                @"home":     @[@"feed", @"feedController", @"newsController"],
                @"messages": @[@"dialogsController", @"messagesController"],
                @"hub":      @[@"menuViewController", @"hubController"],
                @"friends":  @[@"friends", @"friendsController"],
                @"groups":   @[@"groups", @"groupsController", @"communitiesController"],
                @"music":    @[@"music", @"audioController", @"musicController"],
                @"video":    @[@"video", @"videoController"],
                @"clips":    @[@"clips", @"clipsController"],
                @"profile":  @[@"profile", @"profileController"],
                @"overview": @[@"feedback", @"feedbackController", @"overviewController"],
                @"games":    @[@"games", @"gamesController"],
                @"search":   @[@"searchController", @"SearchController"]
            };
            UIViewController *resolvedVC = nil;
            NSString *propDiag = @"-";
            for (NSString *propName in propMap[key]) {
                SEL selProp = NSSelectorFromString(propName);
                if ([host respondsToSelector:selProp]) {
                    @try {
                        id vcObj = ((id (*)(id, SEL))objc_msgSend)(host, selProp);
                        if (!vcObj) {
                            propDiag = [NSString stringWithFormat:@"%@:nil", propName];
                            continue;
                        }
                        propDiag = [NSString stringWithFormat:@"%@:%@", propName, NSStringFromClass([vcObj class])];
                        if ([vcObj isKindOfClass:[UIViewController class]]) {
                            resolvedVC = (UIViewController *)vcObj;
                            break;
                        }
                        if ([vcObj respondsToSelector:@selector(root)]) {
                            id rootObj = ((id (*)(id, SEL))objc_msgSend)(vcObj, @selector(root));
                            if ([rootObj isKindOfClass:[UIViewController class]]) {
                                resolvedVC = (UIViewController *)rootObj;
                                break;
                            }
                            propDiag = [NSString stringWithFormat:@"%@:%@(root:%@)",
                                        propName,
                                        NSStringFromClass([vcObj class]),
                                        rootObj ? NSStringFromClass([rootObj class]) : @"nil"];
                        }
                        if ([vcObj respondsToSelector:selCtrl]) {
                            id innerCtrl = ((id (*)(id, SEL))objc_msgSend)(vcObj, selCtrl);
                            if ([innerCtrl isKindOfClass:[UIViewController class]]) {
                                if (!gStockTabItemClass || [vcObj isKindOfClass:gStockTabItemClass]) {
                                    return vcObj;
                                }
                                resolvedVC = (UIViewController *)innerCtrl;
                                break;
                            }
                        }
                        if ([vcObj isKindOfClass:NSClassFromString(@"NewTabBarItem")]) {
                            SEL selNewMap = NSSelectorFromString(@"bbMqO5la3m1obXBMWpUpziD9pkBRli7g:");
                            id builtFromProp = VKSTTryBuildMainTabItem(host, selNewMap, vcObj, selCtrl, &stage, &isStub);
                            if (builtFromProp) return builtFromProp;
                        } else if ([vcObj isKindOfClass:NSClassFromString(@"TabBarItem")]) {
                            SEL selClassicMap = NSSelectorFromString(@"item:");
                            id builtFromProp = VKSTTryBuildMainTabItem(host, selClassicMap, vcObj, selCtrl, &stage, &isStub);
                            if (builtFromProp) return builtFromProp;
                        }
                    } @catch (NSException *e) {
                        VKSTLog(@"TABS", @"prop build exception=%@", e.reason ?: @"-");
                    }
                }
            }
            if (!resolvedVC && gOriginalTabKeys.count == gOriginalTabControllers.count) {
                NSUInteger origIdx = [gOriginalTabKeys indexOfObject:key];
                if (origIdx != NSNotFound && origIdx < gOriginalTabControllers.count) {
                    UIViewController *origVC = gOriginalTabControllers[origIdx];
                    if ([origVC isKindOfClass:[UIViewController class]]) {
                        resolvedVC = origVC;
                    }
                }
            }
            if (resolvedVC) {
                @try {
                    UIViewController *tabVC = [resolvedVC isKindOfClass:[UINavigationController class]]
                        ? resolvedVC
                        : [[UINavigationController alloc] initWithRootViewController:resolvedVC];
                    id built = ((id (*)(id, SEL, id, id))objc_msgSend)(mainItemCls, selWith, innerObj, tabVC);
                    if (built && [built respondsToSelector:selCtrl]) {
                        id vc = ((id (*)(id, SEL))objc_msgSend)(built, selCtrl);
                        if ([vc isKindOfClass:[UIViewController class]]) return built;
                    }
                } @catch (NSException *e) {
                    VKSTLog(@"TABS", @"prop build exception=%@", e.reason ?: @"-");
                }
            }
            id cfg = [host respondsToSelector:NSSelectorFromString(@"tabBarConfig")]
                ? ((id (*)(id, SEL))objc_msgSend)(host, NSSelectorFromString(@"tabBarConfig"))
                : nil;
            VKSTLog(@"TABS", @"build-fail tab=%@ inner=%@ stage=%ld stub=%d prop=%@ cfg=%@",
                    key,
                    gStockInnerItemClass ? NSStringFromClass(gStockInnerItemClass) : @"nil",
                    (long)stage,
                    isStub ? 1 : 0,
                    propDiag,
                    cfg ? NSStringFromClass([cfg class]) : @"nil");
            return nil;
        }
        id cfg = [host respondsToSelector:NSSelectorFromString(@"tabBarConfig")]
            ? ((id (*)(id, SEL))objc_msgSend)(host, NSSelectorFromString(@"tabBarConfig"))
            : nil;
        VKSTLog(@"TABS", @"build-fail tab=%@ inner=%@ stage=%ld stub=%d cfg=%@",
                key,
                gStockInnerItemClass ? NSStringFromClass(gStockInnerItemClass) : @"nil",
                (long)stage,
                isStub ? 1 : 0,
                cfg ? NSStringFromClass([cfg class]) : @"nil");
        return nil;
    }
    id created = VKSTCreateNewTabBarItemForKey(key);
    if (created && (!gStockTabItemClass || [created isKindOfClass:gStockTabItemClass])) {
        return created;
    }
    return nil;
}

static NSArray *VKSTBuildSelectedNewTabBarItems(id host, NSArray<NSString *> **builtKeysOut) {
    NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
    NSMutableArray *items = [NSMutableArray arrayWithCapacity:selKeys.count];
    NSMutableArray<NSString *> *builtKeys = [NSMutableArray arrayWithCapacity:selKeys.count];
    SEL selCtrl = NSSelectorFromString(@"controller");
    id mapHost = host ?: gMainTabController;
    for (NSString *key in selKeys) {
        id item = gStockNewTabItemsByKey ? gStockNewTabItemsByKey[key] : nil;
        if (!item) {
            id built = VKSTCreateBuiltTabItemForKey(mapHost, key);
            if (built) {
                item = built;
                if (!gStockNewTabItemsByKey) gStockNewTabItemsByKey = [NSMutableDictionary dictionary];
                gStockNewTabItemsByKey[key] = built;
            }
        }
        if (item) {
            if (gStockItemsRequireController && ![item respondsToSelector:selCtrl]) continue;
            if (gStockTabItemClass && ![item isKindOfClass:gStockTabItemClass] && ![item respondsToSelector:selCtrl]) continue;
            [items addObject:item];
            [builtKeys addObject:key];
        }
    }
    if (builtKeysOut) *builtKeysOut = [builtKeys copy];
    return items;
}

static NSArray<UIViewController *> *VKSTUnwrapControllers(NSArray<UIViewController *> *vcs) {
    if (!gUnifiedMusicTab || vcs.count == 0) return vcs;
    NSMutableArray<UIViewController *> *raw = [NSMutableArray arrayWithCapacity:vcs.count];
    for (UIViewController *vc in vcs) {
        if (vc == gUnifiedMusicTab && gUnifiedMusicTab.originalMusicController) {
            [raw addObject:gUnifiedMusicTab.originalMusicController];
        } else {
            [raw addObject:vc];
        }
    }
    return [raw copy];
}

static NSArray<UIViewController *> *VKSTPrepareControllersFromMain(id host, NSInteger kind, NSArray<UIViewController *> *vcs, NSInteger *defaultIndexOut) {
    if (defaultIndexOut) *defaultIndexOut = NSNotFound;
    if (vcs.count < 2) return vcs;
    NSArray<UIViewController *> *unwrapped = VKSTUnwrapControllers(vcs);
    gTabHostObject = host;
    gTabHostKind = kind;
    gOriginalTabControllers = [unwrapped copy];
    if (!gCatalogTitlesByKey) gCatalogTitlesByKey = [NSMutableDictionary dictionary];

    NSMutableArray<UIViewController *> *outVCs = [NSMutableArray arrayWithCapacity:unwrapped.count];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:unwrapped.count];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:unwrapped.count];
    BOOL replaceMusic = VKSTReplaceMusicTabEnabled();
    if (!replaceMusic && gUnifiedMusicTab) {
        [gUnifiedMusicTab detachOriginalMusicController];
    }

    for (NSUInteger i = 0; i < unwrapped.count; i++) {
        UIViewController *vc = unwrapped[i];
        NSString *key = (gCurrentActiveTabKeys.count == unwrapped.count) ? gCurrentActiveTabKeys[i] : VKSTKeyForController(vc, i);
        NSString *title = VKSTTitleForController(vc, i);
        if (title.length > 0 && ![title hasPrefix:@"Вкладка "] && gCatalogTitlesByKey[key].length == 0) {
            gCatalogTitlesByKey[key] = title;
        }
        if (replaceMusic && VKSTIsMusicKey(key, title)) {
            vc = VKSTCustomMusicTabControllerForOriginal(vc);
        }
        [outVCs addObject:vc];
        [keys addObject:key];
        [titles addObject:title];
    }
    gOriginalTabKeys = [keys copy];
    gOriginalTabTitles = [titles copy];

    NSString *defKey = VKSTDefaultTabKey();
    if (defKey.length > 0 && defaultIndexOut) {
        NSUInteger idx = [keys indexOfObject:defKey];
        if (idx != NSNotFound && idx < outVCs.count) {
            *defaultIndexOut = (NSInteger)idx;
        }
    }
    return outVCs;
}

static void VKSTRecordOriginalTabs(id host, NSInteger kind, NSArray<UIViewController *> *vcs) {
    if (vcs.count < 2) return;
    NSArray<UIViewController *> *unwrapped = VKSTUnwrapControllers(vcs);
    gTabHostObject = host;
    gTabHostKind = kind;
    gOriginalTabControllers = [unwrapped copy];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:unwrapped.count];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:unwrapped.count];
    if (!gCatalogTitlesByKey) gCatalogTitlesByKey = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < unwrapped.count; i++) {
        NSString *k = VKSTKeyForController(unwrapped[i], i);
        NSString *t = VKSTTitleForController(unwrapped[i], i);
        [keys addObject:k];
        [titles addObject:t];
        if (t.length > 0 && ![t hasPrefix:@"Вкладка "] && gCatalogTitlesByKey[k].length == 0) {
            gCatalogTitlesByKey[k] = t;
        }
    }
    gOriginalTabKeys = [keys copy];
    gOriginalTabTitles = [titles copy];
    if (gStockActiveTabKeys.count == 0 && keys.count >= 2) {
        gStockActiveTabKeys = [keys copy];
        VKSTRebuildCatalogTabKeys();
    }
    VKSTLog(@"TABS", @"captured kind=%ld count=%lu titles=[%@]", (long)kind, (unsigned long)titles.count, [titles componentsJoinedByString:@","]);
}

static NSArray<UIViewController *> *VKSTBuildFilteredTabs(NSInteger *defaultIndexOut) {
    if (defaultIndexOut) *defaultIndexOut = NSNotFound;
    if (gOriginalTabControllers.count == 0) return @[];

    if (gMainTabController) {
        NSString *defKey = VKSTDefaultTabKey();
        if (defKey.length > 0 && defaultIndexOut) {
            NSUInteger idx = [gOriginalTabKeys indexOfObject:defKey];
            if (idx != NSNotFound && idx < gOriginalTabControllers.count) {
                *defaultIndexOut = (NSInteger)idx;
            }
        }
        return gOriginalTabControllers;
    }

    NSArray<NSString *> *selected = VKSTSelectedTabKeys();
    NSMutableArray<UIViewController *> *filtered = [NSMutableArray array];
    NSMutableArray<NSString *> *filteredKeys = [NSMutableArray array];

    BOOL replaceMusic = VKSTReplaceMusicTabEnabled();
    if (!replaceMusic && gUnifiedMusicTab) {
        [gUnifiedMusicTab detachOriginalMusicController];
    }
    for (NSString *key in selected) {
        NSUInteger i = [gOriginalTabKeys indexOfObject:key];
        if (i != NSNotFound && i < gOriginalTabControllers.count) {
            UIViewController *vc = gOriginalTabControllers[i];
            if (replaceMusic && VKSTIsMusicTabAtIndex(i)) {
                vc = VKSTCustomMusicTabControllerForOriginal(vc);
            }
            [filtered addObject:vc];
            [filteredKeys addObject:key];
            if (filtered.count >= 6) break;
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
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now >= gStartupEnforceUntil) return NSNotFound;
    NSInteger defIdx = NSNotFound;
    VKSTBuildFilteredTabs(&defIdx);
    return defIdx;
}

static void VKSTStartDefaultTabEnforcementWindow(void) {
    NSInteger defIdx = NSNotFound;
    VKSTBuildFilteredTabs(&defIdx);
    if (defIdx != NSNotFound) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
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
    if (gMainTabController) {
        NSArray<NSString *> *prevKeys = gCurrentActiveTabKeys;
        NSArray<NSString *> *builtKeys = nil;
        NSArray *items = VKSTBuildSelectedNewTabBarItems(gMainTabController, &builtKeys);
        VKSTLog(@"TABS", @"applyPrefs built=[%@] count=%lu host=%@ kind=%ld",
                [builtKeys componentsJoinedByString:@","],
                (unsigned long)items.count,
                gTabHostObject ? NSStringFromClass([gTabHostObject class]) : @"nil",
                (long)gTabHostKind);
        if (items.count >= 2) {
            gCurrentActiveTabKeys = builtKeys;
            BOOL prevApplying = gApplyingMainItems;
            gApplyingMainItems = YES;
            SEL selAnim = NSSelectorFromString(@"setItems:animated:");
            SEL selPlain = NSSelectorFromString(@"setItems:");
            if (gOrigMainSetItemsAnimated) {
                gOrigMainSetItemsAnimated(gMainTabController, selAnim, items, NO);
            } else if ([gMainTabController respondsToSelector:selAnim]) {
                ((void (*)(id, SEL, NSArray *, BOOL))objc_msgSend)(gMainTabController, selAnim, items, NO);
            } else if (gOrigMainSetItems) {
                gOrigMainSetItems(gMainTabController, selPlain, items);
            }
            gApplyingMainItems = prevApplying;
        }
        BOOL sameKeys = (!prevKeys || (builtKeys && [prevKeys isEqualToArray:builtKeys]));
        if (sameKeys && gTabHostObject && gOriginalTabControllers.count >= 2) {
            NSInteger unusedIdx = NSNotFound;
            NSArray<UIViewController *> *prepared = VKSTPrepareControllersFromMain(gTabHostObject, gTabHostKind, gOriginalTabControllers, &unusedIdx);
            if (gTabHostKind == 1 && gOrigDSUISetVCs) {
                gOrigDSUISetVCs(gTabHostObject, NSSelectorFromString(@"setViewControllers:"), prepared);
            } else if (gTabHostKind == 2 && gOrigUITabSetVCsAnim) {
                gOrigUITabSetVCsAnim(gTabHostObject, @selector(setViewControllers:animated:), prepared, NO);
            } else if (gTabHostKind == 2 && gOrigUITabSetVCs) {
                gOrigUITabSetVCs(gTabHostObject, @selector(setViewControllers:), prepared);
            }
        }
        gDidAttachDockRecognizer = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            VKSTAttachDockTapIfNeeded();
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            gDidAttachDockRecognizer = NO;
            VKSTAttachDockTapIfNeeded();
        });

        if (selectDefaultIfNeeded && gTabHostObject) {
            NSString *defKey = VKSTDefaultTabKey();
            NSUInteger defIdx = (defKey.length > 0 && builtKeys) ? [builtKeys indexOfObject:defKey] : NSNotFound;
            if (defIdx != NSNotFound && defIdx < builtKeys.count) {
                VKSTApplySelectedIndexDirect(gTabHostObject, gTabHostKind, (NSInteger)defIdx);
                __weak id weakHost = gTabHostObject;
                NSInteger kind = gTabHostKind;
                dispatch_async(dispatch_get_main_queue(), ^{
                    VKSTApplySelectedIndexDirect(weakHost, kind, (NSInteger)defIdx);
                });
                for (NSNumber *delay in @[@0.35, @1.1]) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        if (CFAbsoluteTimeGetCurrent() < gStartupEnforceUntil) {
                            VKSTApplySelectedIndexDirect(weakHost, kind, (NSInteger)defIdx);
                        }
                    });
                }
            }
        }
        return;
    }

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
                if (CFAbsoluteTimeGetCurrent() < gStartupEnforceUntil) {
                    VKSTApplySelectedIndexDirect(weakHost, kind, defIdx);
                }
            });
        }
    }
}

static BOOL VKSTConsumeTabsCrashGuardIfNeeded(void) {
    static BOOL checked = NO;
    static BOOL tripped = NO;
    if (!checked) {
        checked = YES;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if ([ud boolForKey:@"vkst_tabs_applying_guard"]) {
            tripped = YES;
            [ud removeObjectForKey:kPrefSelectedTabs];
            [ud setBool:NO forKey:@"vkst_tabs_applying_guard"];
            [ud synchronize];
            VKSTLog(@"TABS", @"crash-guard tripped: reset selected tabs");
        }
    }
    return tripped;
}

static void VKST_MainSetItemsAnimated(id self, SEL _cmd, NSArray *items, BOOL animated) {
    gMainTabController = self;
    NSArray *toPass = items;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL guarded = NO;
    if (!gApplyingMainItems && [items isKindOfClass:[NSArray class]] && items.count >= 2) {
        VKSTRecordStockNewTabItems(items);
        if (!VKSTConsumeTabsCrashGuardIfNeeded()) {
            NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
            NSArray<NSString *> *builtKeys = nil;
            NSArray *built = VKSTBuildSelectedNewTabBarItems(self, &builtKeys);
            VKSTLog(@"TABS", @"setItems:anim sel=[%@] built=[%@] count=%lu",
                    [selKeys componentsJoinedByString:@","],
                    [builtKeys componentsJoinedByString:@","],
                    (unsigned long)built.count);
            if (built.count >= 2) {
                toPass = built;
                gCurrentActiveTabKeys = builtKeys;
                [ud setBool:YES forKey:@"vkst_tabs_applying_guard"];
                [ud synchronize];
                guarded = YES;
            }
        }
    }
    BOOL prevApplying = gApplyingMainItems;
    gApplyingMainItems = YES;
    if (gOrigMainSetItemsAnimated) {
        gOrigMainSetItemsAnimated(self, _cmd, toPass, animated);
    }
    gApplyingMainItems = prevApplying;
    if (guarded) {
        [ud setBool:NO forKey:@"vkst_tabs_applying_guard"];
    }
    gDidAttachDockRecognizer = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        VKSTAttachDockTapIfNeeded();
    });
}

static void VKST_MainSetItems(id self, SEL _cmd, NSArray *items) {
    gMainTabController = self;
    NSArray *toPass = items;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL guarded = NO;
    if (!gApplyingMainItems && [items isKindOfClass:[NSArray class]] && items.count >= 2) {
        VKSTRecordStockNewTabItems(items);
        if (!VKSTConsumeTabsCrashGuardIfNeeded()) {
            NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
            NSArray<NSString *> *builtKeys = nil;
            NSArray *built = VKSTBuildSelectedNewTabBarItems(self, &builtKeys);
            VKSTLog(@"TABS", @"setItems sel=[%@] built=[%@] count=%lu",
                    [selKeys componentsJoinedByString:@","],
                    [builtKeys componentsJoinedByString:@","],
                    (unsigned long)built.count);
            if (built.count >= 2) {
                toPass = built;
                gCurrentActiveTabKeys = builtKeys;
                [ud setBool:YES forKey:@"vkst_tabs_applying_guard"];
                [ud synchronize];
                guarded = YES;
            }
        }
    }
    BOOL prevApplying = gApplyingMainItems;
    gApplyingMainItems = YES;
    if (gOrigMainSetItems) {
        gOrigMainSetItems(self, _cmd, toPass);
    }
    gApplyingMainItems = prevApplying;
    if (guarded) {
        [ud setBool:NO forKey:@"vkst_tabs_applying_guard"];
    }
    gDidAttachDockRecognizer = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        VKSTAttachDockTapIfNeeded();
    });
}

static NSUInteger VKST_VAMaxItems(id self, SEL _cmd) {
    NSUInteger orig = gOrigVAMaxItems ? gOrigVAMaxItems(self, _cmd) : 5;
    return (orig >= 6) ? orig : 6;
}

static id VKST_ReturnNilTabItemVC(id self, SEL _cmd, id tbc, NSInteger idx, id vc) {
    return nil;
}

static BOOL VKST_ReturnNoTabIdx(id self, SEL _cmd, id tb, NSUInteger idx) {
    return NO;
}

static id VKST_ReturnNil3Obj(id self, SEL _cmd, id a1, id a2, id a3) {
    return nil;
}

static id VKST_ReturnNilTabUIntObj(id self, SEL _cmd, id tb, NSUInteger idx, id inter) {
    return nil;
}

static id VKST_ReturnNilContextMenu(id self, SEL _cmd, id interaction, CGPoint location) {
    return nil;
}

static void VKST_MainDidLongPress(id self, SEL _cmd, id tb, id arg) {
    VKSTHandleDockLongPress();
}

static void VKST_VA_didLongSelect(id self, SEL _cmd, id tb, NSUInteger idx) {
    VKSTHandleDockLongPress();
}

static void VKST_DSUIItemHandleLongPress(id self, SEL _cmd, id gr) {
    if ([gr isKindOfClass:[UIGestureRecognizer class]]) {
        if (((UIGestureRecognizer *)gr).state == UIGestureRecognizerStateBegan) {
            VKSTHandleDockLongPress();
        }
    }
}

static id VKST_DSUI_initWithViewControllers(id self, SEL _cmd, NSArray<UIViewController *> *vcs, NSInteger selectedIndex) {
    NSArray<UIViewController *> *toPass = vcs;
    NSInteger idxToPass = selectedIndex;

    if ([vcs isKindOfClass:[NSArray class]] && vcs.count >= 2) {
        NSInteger defIdx = NSNotFound;
        if (gMainTabController) {
            toPass = VKSTPrepareControllersFromMain(self, 1, vcs, &defIdx);
        } else {
            VKSTRecordOriginalTabs(self, 1, vcs);
            toPass = VKSTBuildFilteredTabs(&defIdx);
        }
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
        BOOL inWindow = (CFAbsoluteTimeGetCurrent() < gStartupEnforceUntil);
        BOOL shouldSelectDefault = (!gDidApplyDefaultTab || inWindow);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
        }
        if (gMainTabController) {
            NSInteger defIdx = NSNotFound;
            NSArray<UIViewController *> *toPass = VKSTPrepareControllersFromMain(self, 1, vcs, &defIdx);
            if (gOrigDSUISetVCs) {
                gOrigDSUISetVCs(self, _cmd, toPass);
            }
            if (shouldSelectDefault && defIdx != NSNotFound && defIdx < (NSInteger)toPass.count) {
                VKSTApplySelectedIndexDirect(self, 1, defIdx);
                __weak id weakSelf = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    VKSTApplySelectedIndexDirect(weakSelf, 1, defIdx);
                });
            }
            return;
        }
        VKSTRecordOriginalTabs(self, 1, vcs);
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
        BOOL inWindow = (CFAbsoluteTimeGetCurrent() < gStartupEnforceUntil);
        BOOL shouldSelectDefault = (!gDidApplyDefaultTab || inWindow);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
        }
        if (gMainTabController) {
            NSInteger defIdx = NSNotFound;
            NSArray<UIViewController *> *toPass = VKSTPrepareControllersFromMain(self, 2, vcs, &defIdx);
            if (gOrigUITabSetVCsAnim) {
                gOrigUITabSetVCsAnim(self, _cmd, toPass, animated);
            }
            if (shouldSelectDefault && defIdx != NSNotFound && defIdx < (NSInteger)toPass.count) {
                VKSTApplySelectedIndexDirect(self, 2, defIdx);
                __weak id weakSelf = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    VKSTApplySelectedIndexDirect(weakSelf, 2, defIdx);
                });
            }
            return;
        }
        VKSTRecordOriginalTabs(self, 2, vcs);
        VKSTApplyTabBarPreferences(shouldSelectDefault);
        return;
    }
    if (gOrigUITabSetVCsAnim) {
        gOrigUITabSetVCsAnim(self, _cmd, vcs, animated);
    }
}

static void VKST_UITab_setViewControllers(UITabBarController *self, SEL _cmd, NSArray<UIViewController *> *vcs) {
    if ([vcs isKindOfClass:[NSArray class]] && vcs.count >= 2) {
        BOOL inWindow = (CFAbsoluteTimeGetCurrent() < gStartupEnforceUntil);
        BOOL shouldSelectDefault = (!gDidApplyDefaultTab || inWindow);
        if (!gDidApplyDefaultTab) {
            gDidApplyDefaultTab = YES;
            VKSTStartDefaultTabEnforcementWindow();
        }
        if (gMainTabController) {
            NSInteger defIdx = NSNotFound;
            NSArray<UIViewController *> *toPass = VKSTPrepareControllersFromMain(self, 2, vcs, &defIdx);
            if (gOrigUITabSetVCs) {
                gOrigUITabSetVCs(self, _cmd, toPass);
            }
            if (shouldSelectDefault && defIdx != NSNotFound && defIdx < (NSInteger)toPass.count) {
                VKSTApplySelectedIndexDirect(self, 2, defIdx);
                __weak id weakSelf = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    VKSTApplySelectedIndexDirect(weakSelf, 2, defIdx);
                });
            }
            return;
        }
        VKSTRecordOriginalTabs(self, 2, vcs);
        VKSTApplyTabBarPreferences(shouldSelectDefault);
        return;
    }
    if (gOrigUITabSetVCs) {
        gOrigUITabSetVCs(self, _cmd, vcs);
    }
}

static void VKSTRefreshTrackedDockBars(void);

static void VKST_UITab_setSelectedIndex(UITabBarController *self, SEL _cmd, NSUInteger idx) {
    NSInteger enforced = VKSTStartupEnforcedIndex();
    if (enforced != NSNotFound && (NSUInteger)enforced < self.viewControllers.count) {
        idx = (NSUInteger)enforced;
    }
    if (gOrigUITabSetSelectedIndex) {
        gOrigUITabSetSelectedIndex(self, _cmd, idx);
    }
    VKSTRefreshTrackedDockBars();
}

static void VKST_VATab_setSelectedIndex(id self, SEL _cmd, NSUInteger idx) {
    NSInteger enforced = VKSTStartupEnforcedIndex();
    if (enforced != NSNotFound) {
        idx = (NSUInteger)enforced;
    }
    if (gOrigVATabSetSelectedIndex) {
        gOrigVATabSetSelectedIndex(self, _cmd, idx);
    }
    VKSTRefreshTrackedDockBars();
}

static void VKST_VATab_didSelectItem(id self, SEL _cmd, id tabbar, NSInteger idx) {
    gStartupEnforceUntil = 0;
    if (gOrigVATabDidSelect) {
        gOrigVATabDidSelect(self, _cmd, tabbar, idx);
    }
    VKSTRefreshTrackedDockBars();
}

static void VKSTDiscoverTabControllerIfNeeded(void) {
    UIWindow *keyWindow = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { keyWindow = w; break; }
        }
        if (keyWindow) break;
    }
    if (!keyWindow.rootViewController) return;

    Class vkmMainCls = NSClassFromString(@"VKMMainController");
    NSMutableArray<UIViewController *> *queue = [NSMutableArray arrayWithObject:keyWindow.rootViewController];
    while (queue.count > 0) {
        UIViewController *vc = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (!gMainTabController && vkmMainCls && [vc isKindOfClass:vkmMainCls]) {
            gMainTabController = vc;
            if (gStockActiveTabKeys.count == 0) {
                SEL selItems = NSSelectorFromString(@"currentItems");
                if ([vc respondsToSelector:selItems]) {
                    id items = ((id (*)(id, SEL))objc_msgSend)(vc, selItems);
                    if ([items isKindOfClass:[NSArray class]] && [(NSArray *)items count] >= 2) {
                        VKSTRecordStockNewTabItems((NSArray *)items);
                    }
                }
            }
        }
        if (gOriginalTabKeys.count == 0 && [vc isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tbc = (UITabBarController *)vc;
            if (tbc.viewControllers.count >= 2) {
                if (gMainTabController) {
                    NSInteger unusedIdx = NSNotFound;
                    VKSTPrepareControllersFromMain(tbc, 2, tbc.viewControllers, &unusedIdx);
                } else {
                    VKSTRecordOriginalTabs(tbc, 2, tbc.viewControllers);
                }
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

typedef NS_ENUM(NSInteger, VKSTSettingsSection) {
    VKSTSettingsSectionMusic = 0,
    VKSTSettingsSectionInvis,
    VKSTSettingsSectionFeed,
    VKSTSettingsSectionPrivacy,
    VKSTSettingsSectionDock,
    VKSTSettingsSectionDefaultTab,
    VKSTSettingsSectionDiag,
    VKSTSettingsSectionCount
};

@interface VKSTDockOrderViewController : UITableViewController
@end

@implementation VKSTDockOrderViewController {
    NSMutableArray<NSString *> *_keys;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Порядок в доке";
    self.tableView.editing = YES;
    self.tableView.allowsSelection = NO;
    self.tableView.allowsSelectionDuringEditing = NO;
    _keys = [VKSTSelectedTabKeys() mutableCopy];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _keys = [VKSTSelectedTabKeys() mutableCopy];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_keys.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"Слева направо в нижней панели";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"Потяните за правый значок ≡, чтобы изменить порядок кнопок. Изменения применяются сразу.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const kOrderCellId = @"vkst_dock_order_cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kOrderCellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:kOrderCellId];
    }
    NSString *key = _keys[(NSUInteger)indexPath.row];
    cell.textLabel.text = VKSTTitleForTabKey(key);
    NSString *sym = [NSString stringWithFormat:@"%ld.circle.fill", (long)(indexPath.row + 1)];
    cell.imageView.image = [UIImage systemImageNamed:sym];
    cell.imageView.tintColor = [UIColor systemBlueColor];
    cell.showsReorderControl = (_keys.count > 1);
    return cell;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    return NO;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return _keys.count > 1;
}

- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)sourceIndexPath toIndexPath:(NSIndexPath *)destinationIndexPath {
    if (sourceIndexPath.row == destinationIndexPath.row) return;
    if (sourceIndexPath.row < 0 || sourceIndexPath.row >= (NSInteger)_keys.count) return;
    if (destinationIndexPath.row < 0 || destinationIndexPath.row >= (NSInteger)_keys.count) return;
    NSString *moved = _keys[(NSUInteger)sourceIndexPath.row];
    [_keys removeObjectAtIndex:(NSUInteger)sourceIndexPath.row];
    [_keys insertObject:moved atIndex:(NSUInteger)destinationIndexPath.row];
    VKSTMoveSelectedTabKey((NSUInteger)sourceIndexPath.row, (NSUInteger)destinationIndexPath.row);
    VKSTApplyTabBarPreferences(NO);
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSIndexPath *ip in [tableView indexPathsForVisibleRows]) {
            UITableViewCell *c = [tableView cellForRowAtIndexPath:ip];
            if (c && ip.row >= 0 && ip.row < (NSInteger)_keys.count) {
                NSString *sym = [NSString stringWithFormat:@"%ld.circle.fill", (long)(ip.row + 1)];
                c.imageView.image = [UIImage systemImageNamed:sym];
            }
        }
    });
}

@end

@interface VKStealthSettingsViewController : UITableViewController
@end

@implementation VKStealthSettingsViewController {
    NSArray<NSString *> *_dockDisplayKeys;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    VKSTDiscoverTabControllerIfNeeded();
    _dockDisplayKeys = VKSTOrderedDockDisplayKeys();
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
    _dockDisplayKeys = VKSTOrderedDockDisplayKeys();
    [self.tableView reloadData];
}

- (void)setupCreditsFooter {
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    NSString *shortVer = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *buildVer = info[@"CFBundleVersion"] ?: @"1";

    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 96)];
    UILabel *verLbl = [[UILabel alloc] init];
    verLbl.text = [NSString stringWithFormat:@"ВКонтакте %@ (%@)\nMod by alexl2004 v1.3.5", shortVer, buildVer];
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
    return VKSTSettingsSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case VKSTSettingsSectionMusic:      return @"Музыка";
        case VKSTSettingsSectionInvis:      return @"Невидимка";
        case VKSTSettingsSectionFeed:       return @"Лента и оформление";
        case VKSTSettingsSectionPrivacy:    return @"Приватность";
        case VKSTSettingsSectionDock:       return [NSString stringWithFormat:@"Нижняя панель (%lu из 6)", (unsigned long)VKSTSelectedTabKeys().count];
        case VKSTSettingsSectionDefaultTab: return @"Стартовая вкладка";
        case VKSTSettingsSectionDiag:       return @"Диагностика";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case VKSTSettingsSectionMusic:
            return @"Скачивание треков, альбомов и перенос в Яндекс Музыку.";
        case VKSTSettingsSectionInvis:
            return @"Отметить чат прочитанным можно свайпом в списке диалогов.";
        case VKSTSettingsSectionFeed:
            return @"Без рекламы и рекомендаций, звук и видео работают в фоне.";
        case VKSTSettingsSectionPrivacy:
            return @"Режет аналитику и удаляет EXIF/GPS из медиа перед отправкой.";
        case VKSTSettingsSectionDock:
            return @"От 2 до 6 вкладок. Настройки открываются удержанием панели.";
        case VKSTSettingsSectionDefaultTab:
            return @"Открывается сразу при запуске.";
        case VKSTSettingsSectionDiag:
            return @"Включите перед воспроизведением бага, затем скопируйте лог.";
        default:
            return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case VKSTSettingsSectionMusic:      return 2;
        case VKSTSettingsSectionInvis:      return 2;
        case VKSTSettingsSectionFeed:       return 4;
        case VKSTSettingsSectionPrivacy:    return 2;
        case VKSTSettingsSectionDock:       return 1 + (NSInteger)_dockDisplayKeys.count;
        case VKSTSettingsSectionDefaultTab: return MAX((NSInteger)VKSTSelectedTabKeys().count, 1);
        case VKSTSettingsSectionDiag:       return ([VKSTLogger entryCount] > 0) ? 4 : 3;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const kCellId = @"vkst_settings_cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:kCellId];
    }
    cell.tag = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    cell.detailTextLabel.text = nil;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.imageView.image = nil;
    cell.imageView.tintColor = nil;

    if (indexPath.section == VKSTSettingsSectionMusic) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Загрузчик музыки";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.imageView.image = [UIImage systemImageNamed:@"music.note.list"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
        } else {
            NSInteger active = [VKSTMusicDownloader activeDownloadCount];
            NSInteger failed = [VKSTMusicDownloader failedDownloadCount];
            cell.textLabel.text = @"Очередь загрузок";
            cell.imageView.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
            cell.imageView.tintColor = (active > 0) ? [UIColor systemOrangeColor] : (failed > 0 ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
            if (active > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Активно: %ld", (long)active];
            } else if (failed > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Ошибок: %ld", (long)failed];
            }
        }
    } else if (indexPath.section == VKSTSettingsSectionInvis) {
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
    } else if (indexPath.section == VKSTSettingsSectionFeed) {
        UISwitch *sw = [[UISwitch alloc] init];
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Блокировать рекламу";
            sw.on = VKSTAdBlockEnabled();
            [sw addTarget:self action:@selector(toggleAdBlock:) forControlEvents:UIControlEventValueChanged];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"Отключить рекомендации";
            sw.on = VKSTHideRecsEnabled();
            [sw addTarget:self action:@selector(toggleHideRecs:) forControlEvents:UIControlEventValueChanged];
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"Очистить «Меню»";
            sw.on = VKSTCleanMenuEnabled();
            [sw addTarget:self action:@selector(toggleCleanMenu:) forControlEvents:UIControlEventValueChanged];
        } else {
            cell.textLabel.text = @"Музыка и видео в фоне";
            sw.on = VKSTBgPlaybackEnabled();
            [sw addTarget:self action:@selector(toggleBgPlayback:) forControlEvents:UIControlEventValueChanged];
        }
        cell.accessoryView = sw;
    } else if (indexPath.section == VKSTSettingsSectionPrivacy) {
        UISwitch *sw = [[UISwitch alloc] init];
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Отключить телеметрию";
            sw.on = VKSTTelemetryBlockEnabled();
            [sw addTarget:self action:@selector(toggleTelemetryBlock:) forControlEvents:UIControlEventValueChanged];
        } else {
            cell.textLabel.text = @"Удалять метаданные медиа";
            sw.on = VKSTStripMetadataEnabled();
            [sw addTarget:self action:@selector(toggleStripMetadata:) forControlEvents:UIControlEventValueChanged];
        }
        cell.accessoryView = sw;
    } else if (indexPath.section == VKSTSettingsSectionDock) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Порядок кнопок в доке";
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.imageView.image = [UIImage systemImageNamed:@"arrow.up.arrow.down"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            NSUInteger keyIdx = (NSUInteger)(indexPath.row - 1);
            if (keyIdx < _dockDisplayKeys.count) {
                NSString *key = _dockDisplayKeys[keyIdx];
                NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
                cell.textLabel.text = VKSTTitleForTabKey(key);
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [selKeys containsObject:key];
                objc_setAssociatedObject(sw, "vkst_tab_key", key, OBJC_ASSOCIATION_COPY_NONATOMIC);
                [sw addTarget:self action:@selector(toggleTabVisibility:) forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
            }
        }
    } else if (indexPath.section == VKSTSettingsSectionDefaultTab) {
        NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
        if (selKeys.count == 0 || indexPath.row >= (NSInteger)selKeys.count) {
            cell.textLabel.text = @"Вкладки не выбраны";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
        } else {
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            NSString *currentDef = VKSTDefaultTabKey();
            NSInteger defRow = 0;
            if (currentDef.length > 0) {
                NSUInteger idx = [selKeys indexOfObject:currentDef];
                if (idx != NSNotFound) defRow = (NSInteger)idx;
            }
            NSString *key = selKeys[(NSUInteger)indexPath.row];
            cell.textLabel.text = VKSTTitleForTabKey(key);
            cell.accessoryType = (indexPath.row == defRow) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        }
    } else if (indexPath.section == VKSTSettingsSectionDiag) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Заблокировано";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Рекл: %ld • Трек: %ld • Отв: %ld",
                                         (long)gBlockedAdsCount,
                                         (long)gBlockedTelemetryCount,
                                         (long)gCleanedResponsesCount];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"Запись логов";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [VKSTLogger isEnabled];
            [sw addTarget:self action:@selector(toggleDiagLogging:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else if (indexPath.row == 2) {
            NSInteger count = [VKSTLogger entryCount];
            cell.textLabel.text = @"Открыть логи";
            cell.detailTextLabel.text = count > 0 ? [NSString stringWithFormat:@"%ld зап.", (long)count] : @"Пусто";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            cell.tag = 603;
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
    if (indexPath.section == VKSTSettingsSectionMusic) {
        UIViewController *vc = (indexPath.row == 0) ? [[VKSTMusicMenuViewController alloc] init] : [[VKSTDownloadsViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [self presentViewController:nav animated:YES completion:nil];
    } else if (indexPath.section == VKSTSettingsSectionDock && indexPath.row == 0) {
        VKSTDockOrderViewController *orderVC = [[VKSTDockOrderViewController alloc] init];
        if (self.navigationController) {
            [self.navigationController pushViewController:orderVC animated:YES];
        } else {
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:orderVC];
            nav.modalPresentationStyle = UIModalPresentationPageSheet;
            [self presentViewController:nav animated:YES completion:nil];
        }
    } else if (indexPath.section == VKSTSettingsSectionDefaultTab) {
        NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
        if (indexPath.row >= 0 && indexPath.row < (NSInteger)selKeys.count) {
            NSString *key = selKeys[(NSUInteger)indexPath.row];
            VKSTSetDefaultTabKey(key);
            VKSTApplyTabBarPreferences(YES);
            [tableView reloadData];
        }
    } else if (indexPath.section == VKSTSettingsSectionDiag) {
        if (indexPath.row == 2) {
            VKSTLogsViewController *logsVC = [[VKSTLogsViewController alloc] init];
            if (self.navigationController) {
                [self.navigationController pushViewController:logsVC animated:YES];
            } else {
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:logsVC];
                nav.modalPresentationStyle = UIModalPresentationPageSheet;
                [self presentViewController:nav animated:YES completion:nil];
            }
        } else if (indexPath.row == 3) {
            [UIPasteboard generalPasteboard].string = [VKSTLogger formattedLogText];
            UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            [h impactOccurred];
            UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
            if (cell && cell.tag == 603) {
                cell.textLabel.text = @"Скопировано в буфер";
                __weak UITableView *weakTV = tableView;
                NSIndexPath *capturedIP = [indexPath copy];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    UITableViewCell *c = [weakTV cellForRowAtIndexPath:capturedIP];
                    if (c && c.tag == 603) c.textLabel.text = @"Скопировать все логи";
                });
            }
        }
    }
}

- (void)toggleDiagLogging:(UISwitch *)sender {
    [VKSTLogger setEnabled:sender.isOn];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:VKSTSettingsSectionDiag] withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)toggleBgPlayback:(UISwitch *)sender {
    __atomic_store_n(&gCachedBgPlayback, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefBgPlayback];
    VKSTLog(@"UI", @"toggle bgPlayback=%d", sender.isOn ? 1 : 0);
}

- (void)toggleLiquidGlassDock:(UISwitch *)sender {
    __atomic_store_n(&gCachedLiquidGlassDock, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefLiquidGlassDock];
    VKSTRefreshTrackedDockBars();
    VKSTLog(@"UI", @"toggle liquidGlassDock=%d", sender.isOn ? 1 : 0);
}

- (void)toggleAntiRead:(UISwitch *)sender {
    __atomic_store_n(&gCachedAntiRead, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefAntiRead];
    VKSTLog(@"UI", @"toggle antiRead=%d", sender.isOn ? 1 : 0);
}

- (void)toggleAntiTyping:(UISwitch *)sender {
    __atomic_store_n(&gCachedAntiTyping, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefAntiTyping];
    VKSTLog(@"UI", @"toggle antiTyping=%d", sender.isOn ? 1 : 0);
}

- (void)toggleAdBlock:(UISwitch *)sender {
    __atomic_store_n(&gCachedAdBlock, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefAdBlock];
    if (sender.isOn) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSArray *caches = nil;
            if (gFeedCaches) {
                @synchronized(gFeedCaches) {
                    caches = [gFeedCaches allObjects];
                }
            }
            for (id fc in caches) {
                SEL selClear = NSSelectorFromString(@"clear");
                if ([fc respondsToSelector:selClear]) ((void (*)(id, SEL))objc_msgSend)(fc, selClear);
            }
        });
    }
    VKSTLog(@"UI", @"toggle adBlock=%d", sender.isOn ? 1 : 0);
}

- (void)toggleCleanMenu:(UISwitch *)sender {
    __atomic_store_n(&gCachedCleanMenu, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefCleanMenu];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray *cvs = nil;
        if (gShowcaseColViews) {
            @synchronized(gShowcaseColViews) {
                cvs = [gShowcaseColViews allObjects];
            }
        }
        for (UICollectionView *cv in cvs) {
            [cv.collectionViewLayout invalidateLayout];
            [cv setNeedsLayout];
            [cv layoutIfNeeded];
        }
        NSArray *locs = nil;
        if (gServiceLocators) {
            @synchronized(gServiceLocators) {
                locs = [gServiceLocators allObjects];
            }
        }
        for (id loc in locs) {
            SEL selRefresh = NSSelectorFromString(@"clearShowcaseCacheAndRequestUpdate");
            if ([loc respondsToSelector:selRefresh]) ((void (*)(id, SEL))objc_msgSend)(loc, selRefresh);
        }
    });
    VKSTLog(@"UI", @"toggle cleanMenu=%d", sender.isOn ? 1 : 0);
}

- (void)toggleTelemetryBlock:(UISwitch *)sender {
    __atomic_store_n(&gCachedTelBlock, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefTelemetryBlock];
    VKSTLog(@"UI", @"toggle telemetryBlock=%d", sender.isOn ? 1 : 0);
}

- (void)toggleHideRecs:(UISwitch *)sender {
    __atomic_store_n(&gCachedHideRecs, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefHideRecs];
    if (sender.isOn) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSArray *caches = nil;
            if (gFeedCaches) {
                @synchronized(gFeedCaches) {
                    caches = [gFeedCaches allObjects];
                }
            }
            for (id fc in caches) {
                SEL selClear = NSSelectorFromString(@"clear");
                if ([fc respondsToSelector:selClear]) ((void (*)(id, SEL))objc_msgSend)(fc, selClear);
            }
        });
    }
    VKSTLog(@"UI", @"toggle hideRecs=%d", sender.isOn ? 1 : 0);
}

- (void)toggleStripMetadata:(UISwitch *)sender {
    __atomic_store_n(&gCachedStripMeta, sender.isOn, __ATOMIC_RELEASE);
    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:kPrefStripMetadata];
    VKSTLog(@"UI", @"toggle stripMetadata=%d", sender.isOn ? 1 : 0);
}

- (void)toggleTabVisibility:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, "vkst_tab_key");
    if (![key isKindOfClass:[NSString class]] || key.length == 0) return;

    if (sender.isOn && gMainTabController) {
        NSString *nk = VKSTNormalizeTabKey(key);
        id cached = gStockNewTabItemsByKey ? gStockNewTabItemsByKey[nk] : nil;
        if (!cached) {
            id built = VKSTCreateBuiltTabItemForKey(gMainTabController, nk);
            if (built) {
                if (!gStockNewTabItemsByKey) gStockNewTabItemsByKey = [NSMutableDictionary dictionary];
                gStockNewTabItemsByKey[nk] = built;
            } else {
                sender.on = NO;
                UINotificationFeedbackGenerator *nf = [[UINotificationFeedbackGenerator alloc] init];
                [nf notificationOccurred:UINotificationFeedbackTypeWarning];
                UITableViewHeaderFooterView *hdr = [self.tableView headerViewForSection:VKSTSettingsSectionDock];
                if (hdr) {
                    hdr.textLabel.text = @"Недоступно для этой панели";
                    [hdr.textLabel sizeToFit];
                    __weak typeof(self) weakSelf = self;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        UITableViewHeaderFooterView *h = [weakSelf.tableView headerViewForSection:VKSTSettingsSectionDock];
                        if (h) {
                            h.textLabel.text = [NSString stringWithFormat:@"Нижняя панель (%lu из 6)", (unsigned long)VKSTSelectedTabKeys().count];
                            [h.textLabel sizeToFit];
                        }
                    });
                }
                return;
            }
        }
    }

    BOOL ok = VKSTSetTabKeyEnabled(key, sender.isOn);
    if (!ok) {
        sender.on = !sender.isOn;
        UINotificationFeedbackGenerator *nf = [[UINotificationFeedbackGenerator alloc] init];
        [nf notificationOccurred:UINotificationFeedbackTypeWarning];
        UITableViewHeaderFooterView *hdr = [self.tableView headerViewForSection:VKSTSettingsSectionDock];
        if (hdr) {
            hdr.textLabel.text = sender.isOn ? @"Максимум 6 вкладок" : @"Минимум 2 вкладки";
            [hdr.textLabel sizeToFit];
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UITableViewHeaderFooterView *h = [weakSelf.tableView headerViewForSection:VKSTSettingsSectionDock];
                if (h) {
                    h.textLabel.text = [NSString stringWithFormat:@"Нижняя панель (%lu из 6)", (unsigned long)VKSTSelectedTabKeys().count];
                    [h.textLabel sizeToFit];
                }
            });
        }
        return;
    }

    NSArray<NSString *> *selKeys = VKSTSelectedTabKeys();
    NSString *curDef = VKSTDefaultTabKey();
    if (curDef.length > 0 && ![selKeys containsObject:curDef]) {
        VKSTSetDefaultTabKey(selKeys.firstObject ?: @"");
    }

    VKSTApplyTabBarPreferences(NO);
    UITableViewHeaderFooterView *hdr = [self.tableView headerViewForSection:VKSTSettingsSectionDock];
    if (hdr) {
        hdr.textLabel.text = [NSString stringWithFormat:@"Нижняя панель (%lu из 6)", (unsigned long)selKeys.count];
        [hdr.textLabel sizeToFit];
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:VKSTSettingsSectionDefaultTab] withRowAnimation:UITableViewRowAnimationNone];
}

@end

#pragma mark - VK Settings Screen Injection (Button in NavBar + Native Row Card)

@interface VKSTSettingsInjector : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)openStealthFromSender:(id)sender;
- (void)markDialogReadFromSender:(id)sender;
- (void)popMusicScreenFromSender:(id)sender;
- (void)handleDockTap:(UITapGestureRecognizer *)gr;
- (void)handleDockLongPress:(UILongPressGestureRecognizer *)gr;
@end

static __weak UIViewController *gLastSettingsHostVC = nil;
static __weak UIViewController *gLastDialogVC = nil;
static __weak UIViewController *gLastMusicPushedVC = nil;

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

- (void)popMusicScreenFromSender:(id)sender {
    UIViewController *vc = gLastMusicPushedVC;
    if (!vc) return;
    if (vc.navigationController && vc.navigationController.viewControllers.count > 1) {
        [vc.navigationController popViewControllerAnimated:YES];
    } else if (vc.presentingViewController) {
        [vc dismissViewControllerAnimated:YES completion:nil];
    }
    if (gUnifiedMusicTab) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [gUnifiedMusicTab updateHeaderBackButton];
        });
    }
}

- (void)markDialogReadFromSender:(id)sender {
    VKSTSetAllowReadWindow(5.0);
    UIViewController *dlg = gLastDialogVC;
    if (dlg) {
        [dlg viewDidAppear:NO];
        for (UIViewController *child in [dlg.childViewControllers copy]) {
            [child viewDidAppear:NO];
        }
    }
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
    if ([sender isKindOfClass:[UIButton class]]) {
        __weak UIButton *weakBtn = (UIButton *)sender;
        [weakBtn setImage:[UIImage systemImageNamed:@"eye.fill"] forState:UIControlStateNormal];
        weakBtn.tintColor = [UIColor systemGreenColor];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIButton *b = weakBtn;
            if (!b) return;
            [b setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
            b.tintColor = [UIColor labelColor];
        });
    } else if ([sender isKindOfClass:[UIBarButtonItem class]]) {
        __weak UIBarButtonItem *weakItem = (UIBarButtonItem *)sender;
        weakItem.image = [UIImage systemImageNamed:@"eye.fill"];
        weakItem.tintColor = [UIColor systemGreenColor];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIBarButtonItem *it = weakItem;
            if (!it) return;
            it.image = [UIImage systemImageNamed:@"eye"];
            it.tintColor = nil;
        });
    }
}

- (void)handleDockTap:(UITapGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateEnded) {
        VKSTRegisterDockTap();
    }
}

- (void)handleDockLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        VKSTHandleDockLongPress();
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

@end

static NSInteger gDockTapCount = 0;
static CFAbsoluteTime gLastDockTapTime = 0;

static UIWindow *VKSTFindKeyWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) return w;
        }
    }
    return nil;
}

static BOOL VKSTControllerContainsSettings(UIViewController *vc) {
    if (!vc) return NO;
    if ([vc isKindOfClass:[VKStealthSettingsViewController class]]) return YES;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        for (UIViewController *child in ((UINavigationController *)vc).viewControllers) {
            if ([child isKindOfClass:[VKStealthSettingsViewController class]]) return YES;
        }
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UIViewController *sel = ((UITabBarController *)vc).selectedViewController;
        if (VKSTControllerContainsSettings(sel)) return YES;
    }
    return NO;
}

static void VKSTPresentStealthSettingsFromAnywhere(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *kw = VKSTFindKeyWindow();
        UIViewController *top = kw.rootViewController;
        while (top.presentedViewController) {
            if (VKSTControllerContainsSettings(top)) return;
            top = top.presentedViewController;
        }
        if (!top || VKSTControllerContainsSettings(top)) return;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[VKStealthSettingsViewController alloc] init]];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:nav animated:YES completion:nil];
    });
}

static void VKSTRegisterDockTap(void) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gLastDockTapTime < 0.08) return;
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

static void VKSTHandleDockLongPress(void) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gLastDockLongPressTime < 0.9) return;
    gLastDockLongPressTime = now;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    VKSTPresentStealthSettingsFromAnywhere();
}

static void VKSTStripDockContextInteractions(UIView *v, NSInteger depth) {
    if (!v || depth > 4) return;
    for (id<UIInteraction> inter in [v.interactions copy]) {
        if ([inter isKindOfClass:[UIContextMenuInteraction class]]) {
            [v removeInteraction:inter];
        }
    }
    for (UIView *sub in v.subviews) {
        VKSTStripDockContextInteractions(sub, depth + 1);
    }
}

static NSHashTable *gTrackedDockBars = nil;

static void VKSTCollectTabItemViews(UIView *root, UIView *bar, NSMutableArray<UIView *> *out, NSInteger depth) {
    if (!root || depth > 4 || root.tag == 99410) return;
    if (root != bar && !root.hidden && root.alpha > 0.05) {
        NSString *cn = NSStringFromClass(root.class);
        BOOL isItem = ([cn containsString:@"TabBarItem"] || [cn containsString:@"UITabBarButton"]);
        if (!isItem && [root isKindOfClass:[UIControl class]] && root.bounds.size.width >= 28 && root.bounds.size.height >= 28) {
            isItem = YES;
        }
        if (isItem) {
            [out addObject:root];
            return;
        }
    }
    for (UIView *sub in root.subviews) {
        VKSTCollectTabItemViews(sub, bar, out, depth + 1);
    }
}

static BOOL VKSTViewContainsTabItems(UIView *v, UIView *bar) {
    NSMutableArray<UIView *> *tmp = [NSMutableArray array];
    VKSTCollectTabItemViews(v, bar, tmp, 0);
    return tmp.count > 0;
}

static NSInteger VKSTActiveDockTabIndex(UIView *bar, NSArray<UIView *> *items) {
    id host = gTabHostObject;
    if (host) {
        if ([host isKindOfClass:[UITabBarController class]]) {
            NSUInteger idx = ((UITabBarController *)host).selectedIndex;
            if (idx < items.count) return (NSInteger)idx;
        } else if ([host respondsToSelector:@selector(selectedIndex)]) {
            NSInteger idx = ((NSInteger (*)(id, SEL))objc_msgSend)(host, @selector(selectedIndex));
            if (idx >= 0 && (NSUInteger)idx < items.count) return idx;
        }
    }
    if ([bar isKindOfClass:[UITabBar class]]) {
        UITabBar *tb = (UITabBar *)bar;
        if (tb.selectedItem) {
            NSUInteger idx = [tb.items indexOfObject:tb.selectedItem];
            if (idx != NSNotFound && idx < items.count) return (NSInteger)idx;
        }
    }
    for (NSUInteger i = 0; i < items.count; i++) {
        UIView *it = items[i];
        if ([it respondsToSelector:@selector(isSelected)]) {
            BOOL sel = ((BOOL (*)(id, SEL))objc_msgSend)(it, @selector(isSelected));
            if (sel) return (NSInteger)i;
        }
    }
    return items.count > 0 ? 0 : NSNotFound;
}

static void VKSTApplyLiquidGlassToTabBar(UIView *bar) {
    if (!bar || bar.bounds.size.width < 120 || bar.bounds.size.height < 30) return;
    if (!gTrackedDockBars) gTrackedDockBars = [NSHashTable weakObjectsHashTable];
    if (![gTrackedDockBars containsObject:bar]) [gTrackedDockBars addObject:bar];

    UIView *container = objc_getAssociatedObject(bar, "vkst_lg_container");
    if (!VKSTLiquidGlassDockEnabled()) {
        if (container) container.hidden = YES;
        UIColor *savedBg = objc_getAssociatedObject(bar, "vkst_lg_orig_bg");
        if (savedBg) {
            bar.backgroundColor = [savedBg isKindOfClass:[NSNull class]] ? nil : savedBg;
            objc_setAssociatedObject(bar, "vkst_lg_orig_bg", nil, OBJC_ASSOCIATION_ASSIGN);
        }
        for (UIView *sub in bar.subviews) {
            if (objc_getAssociatedObject(sub, "vkst_lg_hidden_bg") != nil) {
                sub.hidden = NO;
                sub.alpha = 1.0;
                objc_setAssociatedObject(sub, "vkst_lg_hidden_bg", nil, OBJC_ASSOCIATION_ASSIGN);
            }
        }
        return;
    }

    if (objc_getAssociatedObject(bar, "vkst_lg_orig_bg") == nil) {
        objc_setAssociatedObject(bar, "vkst_lg_orig_bg", bar.backgroundColor ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    bar.backgroundColor = [UIColor clearColor];
    bar.opaque = NO;
    bar.clipsToBounds = NO;

    for (UIView *sub in bar.subviews) {
        if (sub.tag == 99410) continue;
        if (VKSTViewContainsTabItems(sub, bar)) continue;
        NSString *sc = NSStringFromClass(sub.class);
        BOOL isBgLike = [sub isKindOfClass:[UIVisualEffectView class]] ||
                        [sc containsString:@"BarBackground"] ||
                        [sc containsString:@"Shadow"] ||
                        [sc containsString:@"Separator"] ||
                        sub.bounds.size.height <= 2.5 ||
                        sub.bounds.size.width >= bar.bounds.size.width * 0.85;
        if (isBgLike) {
            sub.hidden = YES;
            sub.alpha = 0.0;
            objc_setAssociatedObject(sub, "vkst_lg_hidden_bg", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    NSMutableArray<UIView *> *items = [NSMutableArray array];
    VKSTCollectTabItemViews(bar, bar, items, 0);
    [items sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ax = [a convertRect:a.bounds toView:bar].origin.x;
        CGFloat bx = [b convertRect:b.bounds toView:bar].origin.x;
        if (ax < bx) return NSOrderedAscending;
        if (ax > bx) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    CGRect itemsRect = CGRectNull;
    for (UIView *it in items) {
        CGRect r = [it convertRect:it.bounds toView:bar];
        itemsRect = CGRectIsNull(itemsRect) ? r : CGRectUnion(itemsRect, r);
    }

    CGFloat padX = 14.0;
    CGFloat w = MAX(120.0, bar.bounds.size.width - padX * 2.0);
    CGFloat topY = 2.0;
    CGFloat h = 58.0;
    if (!CGRectIsNull(itemsRect) && itemsRect.size.height >= 28.0) {
        topY = MAX(0.0, itemsRect.origin.y - 4.0);
        h = MIN(bar.bounds.size.height - topY, MAX(54.0, itemsRect.size.height + 8.0));
    } else {
        CGFloat safeB = bar.safeAreaInsets.bottom;
        topY = MAX(2.0, bar.bounds.size.height - safeB - h - 2.0);
    }
    CGFloat radius = h * 0.5;
    BOOL isDark = (bar.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);

    UIVisualEffectView *glassView = nil;
    UIView *pillView = nil;
    if (!container) {
        container = [[UIView alloc] initWithFrame:CGRectMake(padX, topY, w, h)];
        container.tag = 99410;
        container.userInteractionEnabled = NO;

        Class glassCls = NSClassFromString(@"UIGlassEffect");
        UIVisualEffect *eff = nil;
        if (glassCls) {
            SEL selStyle = NSSelectorFromString(@"effectWithStyle:");
            if ([glassCls respondsToSelector:selStyle]) {
                eff = ((id (*)(id, SEL, NSInteger))objc_msgSend)(glassCls, selStyle, 0);
            }
            if (!eff) eff = [[glassCls alloc] init];
            SEL selInter = NSSelectorFromString(@"setInteractive:");
            if (eff && [eff respondsToSelector:selInter]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(eff, selInter, YES);
            }
        }
        if (!eff) {
            eff = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
        }

        glassView = [[UIVisualEffectView alloc] initWithEffect:eff];
        glassView.tag = 99411;
        glassView.userInteractionEnabled = NO;
        glassView.clipsToBounds = YES;
        [container addSubview:glassView];

        pillView = [[UIView alloc] initWithFrame:CGRectZero];
        pillView.tag = 99412;
        pillView.userInteractionEnabled = NO;
        pillView.hidden = YES;
        [glassView.contentView addSubview:pillView];

        [bar insertSubview:container atIndex:0];
        objc_setAssociatedObject(bar, "vkst_lg_container", container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        glassView = (UIVisualEffectView *)[container viewWithTag:99411];
        pillView = [container viewWithTag:99412];
    }

    container.hidden = NO;
    container.frame = CGRectMake(padX, topY, w, h);
    container.layer.shadowColor = [UIColor blackColor].CGColor;
    container.layer.shadowOpacity = isDark ? 0.36f : 0.14f;
    container.layer.shadowRadius = 18.0f;
    container.layer.shadowOffset = CGSizeMake(0.0, 6.0);
    container.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:container.bounds cornerRadius:radius].CGPath;
    [bar sendSubviewToBack:container];

    glassView.frame = container.bounds;
    glassView.layer.cornerRadius = radius;
    glassView.layer.cornerCurve = kCACornerCurveContinuous;
    glassView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
    glassView.layer.borderColor = (isDark ? [[UIColor whiteColor] colorWithAlphaComponent:0.20] : [[UIColor whiteColor] colorWithAlphaComponent:0.55]).CGColor;

    NSInteger activeIdx = VKSTActiveDockTabIndex(bar, items);
    if (activeIdx != NSNotFound && (NSUInteger)activeIdx < items.count) {
        UIView *activeItem = items[(NSUInteger)activeIdx];
        CGRect ir = [activeItem convertRect:activeItem.bounds toView:glassView.contentView];
        CGFloat pillH = MAX(42.0, h - 8.0);
        CGFloat pillW = MAX(56.0, MIN(ir.size.width + 6.0, w - 12.0));
        CGFloat pillX = MAX(4.0, MIN(w - pillW - 4.0, CGRectGetMidX(ir) - pillW * 0.5));
        CGRect targetFrame = CGRectMake(pillX, (h - pillH) * 0.5, pillW, pillH);
        pillView.backgroundColor = isDark ? [[UIColor whiteColor] colorWithAlphaComponent:0.16] : [[UIColor blackColor] colorWithAlphaComponent:0.07];
        pillView.layer.cornerRadius = pillH * 0.5;
        pillView.layer.cornerCurve = kCACornerCurveContinuous;
        if (pillView.hidden || CGRectIsEmpty(pillView.frame)) {
            pillView.frame = targetFrame;
            pillView.hidden = NO;
        } else if (!CGRectEqualToRect(pillView.frame, targetFrame)) {
            [UIView animateWithDuration:0.36 delay:0.0 usingSpringWithDamping:0.78 initialSpringVelocity:0.6 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
                pillView.frame = targetFrame;
            } completion:nil];
        }
    } else {
        pillView.hidden = YES;
    }
}

static void VKSTRefreshTrackedDockBars(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gTrackedDockBars) {
            for (UIView *bar in [gTrackedDockBars allObjects]) {
                VKSTApplyLiquidGlassToTabBar(bar);
            }
        }
        gDidAttachDockRecognizer = NO;
        VKSTAttachDockTapIfNeeded();
    });
}

static void VKSTAttachDockTapInTree(UIView *v, NSInteger depth) {
    if (!v || depth > 8) return;
    NSString *cls = NSStringFromClass(v.class).lowercaseString;
    BOOL isTabBar = [v isKindOfClass:[UITabBar class]] ||
                    ([cls containsString:@"tabbar"] && v.bounds.size.height > 30 && v.bounds.size.height < 130 && v.bounds.size.width > 120);
    if (isTabBar) {
        VKSTStripDockContextInteractions(v, 0);
        if (objc_getAssociatedObject(v, "vkst_dock_longpress") == nil) {
            UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:[VKSTSettingsInjector shared]
                                                                                            action:@selector(handleDockLongPress:)];
            lp.minimumPressDuration = 0.45;
            lp.cancelsTouchesInView = YES;
            lp.delegate = [VKSTSettingsInjector shared];
            [v addGestureRecognizer:lp];
            objc_setAssociatedObject(v, "vkst_dock_longpress", lp, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        VKSTApplyLiquidGlassToTabBar(v);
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

static BOOL VKSTIsSkippableUIHierarchyClass(NSString *clsLower) {
    static NSArray<NSString *> *sSkip;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sSkip = @[@"feed", @"dialog", @"chat", @"conversation", @"video", @"clip", @"story", @"stories",
                  @"photo", @"gallery", @"player", @"audio", @"music", @"comment", @"search", @"profile", @"wall"];
    });
    for (NSString *k in sSkip) {
        if ([clsLower containsString:k]) return YES;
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
    NSString *clsLower = NSStringFromClass(vc.class).lowercaseString;
    if (VKSTIsSkippableUIHierarchyClass(clsLower)) return NO;
    if (vc.isViewLoaded && VKSTHasSettingsHeaderLabel(vc.view, vc.view, 0)) {
        return YES;
    }
    return NO;
}

static void VKSTInjectIntoSettingsScreen(UIViewController *vc) {
    gLastSettingsHostVC = vc;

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
        if (vc.navigationItem.rightBarButtonItems.count > 0) {
            NSMutableArray *items = [vc.navigationItem.rightBarButtonItems mutableCopy];
            [items insertObject:item atIndex:0];
            vc.navigationItem.rightBarButtonItems = items;
        } else {
            vc.navigationItem.rightBarButtonItems = @[item];
        }
        objc_setAssociatedObject(vc, "vkst_nav_injected", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    BOOL navBarHidden = (!vc.navigationController ||
                         vc.navigationController.navigationBarHidden ||
                         vc.navigationController.navigationBar.hidden ||
                         vc.navigationController.navigationBar.alpha < 0.1);
    BOOL hasCustomHeader = VKSTHasSettingsHeaderLabel(vc.view, vc.view, 0);

    if (navBarHidden || hasCustomHeader) {
        UIButton *existing = objc_getAssociatedObject(vc, "vkst_newdesign_btn");
        if (!existing) {
            UIButton *btn = nil;
            if (@available(iOS 15.0, *)) {
                UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
                cfg.image = [UIImage systemImageNamed:@"eye.slash.fill"
                                    withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium]];
                cfg.baseForegroundColor = [UIColor labelColor];
                cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 6);
                btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
            } else {
                btn = [UIButton buttonWithType:UIButtonTypeSystem];
                [btn setImage:[UIImage systemImageNamed:@"eye.slash.fill"] forState:UIControlStateNormal];
                btn.tintColor = [UIColor labelColor];
            }
            btn.accessibilityLabel = @"Настройки мода";
            btn.translatesAutoresizingMaskIntoConstraints = NO;
            [btn addTarget:[VKSTSettingsInjector shared]
                    action:@selector(openStealthFromSender:)
          forControlEvents:UIControlEventTouchUpInside];

            [vc.view addSubview:btn];
            [NSLayoutConstraint activateConstraints:@[
                [btn.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor constant:4],
                [btn.trailingAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
                [btn.widthAnchor constraintEqualToConstant:40],
                [btn.heightAnchor constraintEqualToConstant:40]
            ]];
            objc_setAssociatedObject(vc, "vkst_newdesign_btn", btn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            existing = btn;
        }
        [vc.view bringSubviewToFront:existing];
    }
}

static NSSet<NSString *> *VKSTMenuServiceTitles(void) {
    static NSSet *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [NSSet setWithArray:@[
            @"Друзья", @"Сообщества", @"Музыка", @"Клипы", @"Видео", @"Маркет", @"Настройки",
            @"Закладки", @"Фото", @"Тренировки", @"Игры", @"Стикеры", @"Знакомства", @"Подарки",
            @"Билеты", @"Погода", @"Ещё", @"Friends", @"Communities", @"Music", @"Clips",
            @"Video", @"Market", @"Settings", @"Bookmarks", @"Photos", @"More"
        ]];
    });
    return s;
}

static BOOL VKSTSubHasServiceLabel(UIView *v, NSInteger depth) {
    if (!v || depth > 7) return NO;
    if ([v isKindOfClass:[UILabel class]] && [VKSTMenuServiceTitles() containsObject:((UILabel *)v).text ?: @""]) return YES;
    for (UIView *sub in v.subviews) if (VKSTSubHasServiceLabel(sub, depth + 1)) return YES;
    return NO;
}

static BOOL VKSTSubHasAnchorLabel(UIView *v, NSInteger depth) {
    if (!v || depth > 7) return NO;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text;
        if ([t isEqualToString:@"Настройки"] || [t isEqualToString:@"Ещё"] ||
            [t isEqualToString:@"Settings"] || [t isEqualToString:@"More"]) return YES;
    }
    for (UIView *sub in v.subviews) if (VKSTSubHasAnchorLabel(sub, depth + 1)) return YES;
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

static BOOL VKSTIsHiddenMenuClassName(NSString *cls) {
    if (cls.length == 0) return NO;
    static NSArray<NSString *> *sHiddenTokens;
    static dispatch_once_t onceH;
    dispatch_once(&onceH, ^{
        sHiddenTokens = @[
            @"HalfTile", @"TileCollection", @"PromoCollection", @"PromoCellViewModel",
            @"PromoSkeleton", @"OnboardingPanel", @"ScrollCollection", @"ScrollCellViewModel",
            @"ScrollSkeleton", @"ScrollItemCollection", @"SectionScroll", @"OzonSectionScroll",
            @"OzonShowMore", @"OzonItem", @"TextCollection", @"UniversalFullWidth",
            @"WidgetsSettings", @"WidgetSettings", @"WidgetsSkeleton", @"TileGridSkeleton",
            @"TileIconSkeleton", @"EmptyCollection", @"EmptyCellViewModel", @"EmptyTileCellViewModel",
            @"SectionGridHeader", @"ShowcaseFooterView", @"EditWidgets", @"CustomizeWidgets",
            @"WidgetsFooter", @"WidgetFooter", @"MenuFooter"
        ];
    });
    for (NSString *tok in sHiddenTokens) {
        if ([cls containsString:tok]) return YES;
    }
    return NO;
}

static BOOL VKSTViewHasWidgetSettingsText(UIView *v, NSInteger depth) {
    if (!v || depth > 5) return NO;
    NSString *txt = nil;
    if ([v isKindOfClass:[UILabel class]]) {
        txt = ((UILabel *)v).text;
    } else if ([v isKindOfClass:[UIButton class]]) {
        txt = ((UIButton *)v).currentTitle ?: ((UIButton *)v).titleLabel.text;
    } else if (v.accessibilityLabel.length > 0) {
        txt = v.accessibilityLabel;
    }
    if (txt.length > 0 && txt.length < 80) {
        NSString *low = [txt lowercaseString];
        if ([low containsString:@"настроить виджет"] ||
            [low containsString:@"редактировать виджет"] ||
            [low containsString:@"configure widget"] ||
            [low containsString:@"customize widget"] ||
            [low containsString:@"edit widget"]) {
            return YES;
        }
    }
    for (UIView *sub in v.subviews) {
        if (VKSTViewHasWidgetSettingsText(sub, depth + 1)) return YES;
    }
    return NO;
}

static BOOL VKSTIsHiddenSupplementaryKind(NSString *kind) {
    NSString *low = kind.lowercaseString ?: @"";
    if (low.length == 0) return NO;
    return ([low containsString:@"footer"] || [low containsString:@"widget"] ||
            [low containsString:@"settings"] || [low containsString:@"sectiongrid"]);
}

static BOOL VKSTIsShowcaseCollectionView(UICollectionView *cv) {
    if (!cv) return NO;
    NSNumber *cached = objc_getAssociatedObject(cv, "vkst_is_showcase_cv");
    if (cached) return cached.boolValue;
    BOOL match = [NSStringFromClass(cv.class) containsString:@"ShowcaseCollectionView"] ||
                 [NSStringFromClass(cv.collectionViewLayout.class) containsString:@"ShowcaseMenuMosaicLayout"];
    objc_setAssociatedObject(cv, "vkst_is_showcase_cv", @(match), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return match;
}

static void (*gOrigMosaicPrepareLayout)(id, SEL) = NULL;
static CGSize (*gOrigMosaicContentSize)(id, SEL) = NULL;
static NSArray<UICollectionViewLayoutAttributes *> *(*gOrigMosaicAttrsInRect)(id, SEL, CGRect) = NULL;
static UICollectionViewLayoutAttributes *(*gOrigMosaicAttrsAtIndexPath)(id, SEL, NSIndexPath *) = NULL;
static UICollectionViewLayoutAttributes *(*gOrigMosaicAttrsForSupp)(id, SEL, NSString *, NSIndexPath *) = NULL;
static UICollectionViewLayoutAttributes *(*gOrigMosaicAttrsForDeco)(id, SEL, NSString *, NSIndexPath *) = NULL;
static UICollectionViewLayoutAttributes *VKSTTransformMosaicAttr(UICollectionViewLayoutAttributes *attr, NSDictionary *st);

static void VKST_mosaicPrepareLayout(UICollectionViewLayout *self, SEL _cmd) {
    if (gOrigMosaicPrepareLayout) gOrigMosaicPrepareLayout(self, _cmd);
    UICollectionView *cv = self.collectionView;
    if (cv && gShowcaseColViews) {
        @synchronized(gShowcaseColViews) {
            [gShowcaseColViews addObject:cv];
        }
    }
    if (!VKSTCleanMenuEnabled() || !cv || !gOrigMosaicAttrsAtIndexPath || !gOrigMosaicContentSize) {
        objc_setAssociatedObject(self, "vkst_mosaic_state", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    NSInteger secCount = [cv numberOfSections];
    NSInteger totalItems = 0;
    for (NSInteger s = 0; s < secCount; s++) {
        totalItems += [cv numberOfItemsInSection:s];
    }
    NSMutableDictionary<NSIndexPath *, NSString *> *cellMap = objc_getAssociatedObject(cv, "vkst_cell_classes");
    NSNumber *prevSig = objc_getAssociatedObject(cv, "vkst_last_item_sig");
    NSInteger sig = (secCount << 16) ^ totalItems;
    if (prevSig && prevSig.integerValue != sig && cellMap) {
        [cellMap removeAllObjects];
    }
    objc_setAssociatedObject(cv, "vkst_last_item_sig", @(sig), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    id ds = cv.dataSource;
    BOOL canItemId = [ds respondsToSelector:@selector(itemIdentifierForIndexPath:)];

    NSMutableSet<NSIndexPath *> *hiddenIPs = [NSMutableSet set];
    NSMutableSet<NSNumber *> *keptSections = [NSMutableSet set];
    NSMutableArray<NSValue *> *keptRects = [NSMutableArray array];
    NSMutableArray<NSValue *> *hiddenRects = [NSMutableArray array];

    for (NSInteger s = 0; s < secCount; s++) {
        NSInteger itemCount = [cv numberOfItemsInSection:s];
        for (NSInteger item = 0; item < itemCount; item++) {
            NSIndexPath *ip = [NSIndexPath indexPathForItem:item inSection:s];
            BOOL isHidden = NO;
            if (canItemId) {
                id itemId = ((id (*)(id, SEL, NSIndexPath *))objc_msgSend)(ds, @selector(itemIdentifierForIndexPath:), ip);
                if (itemId && VKSTIsHiddenMenuClassName(NSStringFromClass([itemId class]))) {
                    isHidden = YES;
                }
            }
            if (!isHidden && cellMap[ip] && VKSTIsHiddenMenuClassName(cellMap[ip])) {
                isHidden = YES;
            }
            UICollectionViewLayoutAttributes *attr = gOrigMosaicAttrsAtIndexPath(self, @selector(layoutAttributesForItemAtIndexPath:), ip);
            if (!attr) continue;
            if (isHidden) {
                [hiddenIPs addObject:ip];
                [hiddenRects addObject:[NSValue valueWithCGRect:attr.frame]];
            } else {
                [keptSections addObject:@(s)];
                [keptRects addObject:[NSValue valueWithCGRect:attr.frame]];
            }
        }
    }

    if (hiddenRects.count == 0) {
        objc_setAssociatedObject(self, "vkst_mosaic_state", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSNumber *clipH = nil;
        if (VKSTCleanMenuEnabled() && gOrigMosaicContentSize && gOrigMosaicAttrsInRect) {
            CGSize rawSz = gOrigMosaicContentSize(self, @selector(collectionViewContentSize));
            CGFloat probeW = ((UICollectionViewLayout *)self).collectionView.bounds.size.width;
            if (probeW < 1.0) probeW = 1000.0;
            CGFloat probeH = rawSz.height > 1.0 ? rawSz.height : 4000.0;
            NSArray<UICollectionViewLayoutAttributes *> *allAttrs = gOrigMosaicAttrsInRect(self, @selector(layoutAttributesForElementsInRect:), CGRectMake(0, 0, probeW, probeH));
            CGFloat maxCellY = 0.0;
            BOOL hasFooterSupp = NO;
            for (UICollectionViewLayoutAttributes *a in allAttrs) {
                if (a.representedElementCategory == UICollectionElementCategoryCell && !a.hidden && a.alpha > 0.01) {
                    maxCellY = MAX(maxCellY, CGRectGetMaxY(a.frame));
                } else if (a.representedElementCategory == UICollectionElementCategorySupplementaryView) {
                    if (VKSTIsHiddenSupplementaryKind(a.representedElementKind)) hasFooterSupp = YES;
                }
            }
            if (hasFooterSupp && maxCellY > 1.0) clipH = @(maxCellY + 24.0);
        }
        objc_setAssociatedObject(self, "vkst_mosaic_footer_clip", clipH, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    objc_setAssociatedObject(self, "vkst_mosaic_footer_clip", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    CGSize origSize = gOrigMosaicContentSize(self, @selector(collectionViewContentSize));
    [keptRects sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        CGFloat ya = CGRectGetMinY(a.CGRectValue);
        CGFloat yb = CGRectGetMinY(b.CGRectValue);
        if (ya < yb) return NSOrderedAscending;
        if (ya > yb) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSMutableArray<NSMutableDictionary *> *bands = [NSMutableArray array];
    for (NSValue *v in keptRects) {
        CGRect r = v.CGRectValue;
        CGFloat rMin = CGRectGetMinY(r);
        CGFloat rMax = CGRectGetMaxY(r);
        NSMutableDictionary *last = bands.lastObject;
        if (last && rMin <= [last[@"origEnd"] doubleValue] + 2.0) {
            if (rMax > [last[@"origEnd"] doubleValue]) last[@"origEnd"] = @(rMax);
        } else {
            [bands addObject:[@{ @"origStart": @(rMin), @"origEnd": @(rMax) } mutableCopy]];
        }
    }

    CGFloat compactedHeight = 1.0;
    for (NSUInteger i = 0; i < bands.count; i++) {
        NSMutableDictionary *b = bands[i];
        CGFloat origStart = [b[@"origStart"] doubleValue];
        CGFloat origEnd = [b[@"origEnd"] doubleValue];
        CGFloat h = MAX(0.0, origEnd - origStart);
        CGFloat newStart = origStart;
        if (i == 0) {
            BOOL hasHiddenAbove = NO;
            for (NSValue *hv in hiddenRects) {
                if (CGRectGetMaxY(hv.CGRectValue) <= origStart + 4.0) {
                    hasHiddenAbove = YES;
                    break;
                }
            }
            if (hasHiddenAbove) newStart = MIN(origStart, 12.0);
        } else {
            NSDictionary *prev = bands[i - 1];
            CGFloat prevOrigEnd = [prev[@"origEnd"] doubleValue];
            CGFloat prevNewEnd = [prev[@"newEnd"] doubleValue];
            BOOL hasHiddenBetween = NO;
            for (NSValue *hv in hiddenRects) {
                CGRect hr = hv.CGRectValue;
                if (CGRectGetMaxY(hr) > prevOrigEnd - 2.0 && CGRectGetMinY(hr) < origStart + 2.0) {
                    hasHiddenBetween = YES;
                    break;
                }
            }
            if (hasHiddenBetween) {
                newStart = prevNewEnd + 12.0;
            } else {
                newStart = prevNewEnd + MAX(0.0, origStart - prevOrigEnd);
            }
        }
        CGFloat newEnd = newStart + h;
        b[@"newStart"] = @(newStart);
        b[@"newEnd"] = @(newEnd);
        b[@"delta"] = @(origStart - newStart);
        compactedHeight = newEnd + 24.0;
    }

    NSMutableDictionary *state = [@{
        @"hiddenIPs": hiddenIPs,
        @"keptSections": keptSections,
        @"bands": bands,
        @"compactedHeight": @(compactedHeight),
        @"origHeight": @(origSize.height)
    } mutableCopy];
    objc_setAssociatedObject(self, "vkst_mosaic_state", state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSDictionary *VKSTFindBandForY(NSArray<NSDictionary *> *bands, CGFloat y) {
    if (bands.count == 0) return nil;
    for (NSDictionary *b in bands) {
        CGFloat s = [b[@"origStart"] doubleValue];
        CGFloat e = [b[@"origEnd"] doubleValue];
        if (y >= s - 16.0 && y <= e + 16.0) return b;
    }
    NSDictionary *nearest = nil;
    CGFloat bestDist = CGFLOAT_MAX;
    for (NSDictionary *b in bands) {
        CGFloat s = [b[@"origStart"] doubleValue];
        CGFloat e = [b[@"origEnd"] doubleValue];
        CGFloat d = (y < s) ? (s - y) : ((y > e) ? (y - e) : 0.0);
        if (d < bestDist) {
            bestDist = d;
            nearest = b;
        }
    }
    return nearest;
}

static UICollectionViewLayoutAttributes *VKSTTransformMosaicAttr(UICollectionViewLayoutAttributes *attr, NSDictionary *st) {
    if (!attr || !st) return attr;
    UICollectionViewLayoutAttributes *c = [attr copy];
    NSSet<NSIndexPath *> *hiddenIPs = st[@"hiddenIPs"];
    NSSet<NSNumber *> *keptSections = st[@"keptSections"];
    NSArray<NSDictionary *> *bands = st[@"bands"];
    CGRect f = c.frame;

    if (c.representedElementCategory == UICollectionElementCategoryCell) {
        if ([hiddenIPs containsObject:c.indexPath]) {
            c.hidden = YES;
            c.alpha = 0.0;
            c.frame = CGRectMake(f.origin.x, 0.0, 0.1, 0.1);
            return c;
        }
        NSDictionary *band = VKSTFindBandForY(bands, CGRectGetMidY(f));
        if (band) {
            f.origin.y -= [band[@"delta"] doubleValue];
            c.frame = f;
        }
        return c;
    }

    if (c.representedElementCategory == UICollectionElementCategorySupplementaryView) {
        BOOL secKept = [keptSections containsObject:@(c.indexPath.section)];
        if (!secKept || VKSTIsHiddenSupplementaryKind(c.representedElementKind)) {
            c.hidden = YES;
            c.alpha = 0.0;
            c.frame = CGRectMake(f.origin.x, 0.0, 0.1, 0.1);
            return c;
        }
        NSDictionary *band = VKSTFindBandForY(bands, CGRectGetMidY(f));
        if (band) {
            f.origin.y -= [band[@"delta"] doubleValue];
            c.frame = f;
        }
        return c;
    }

    NSDictionary *overlapBand = nil;
    for (NSDictionary *b in bands) {
        CGFloat s = [b[@"origStart"] doubleValue];
        CGFloat e = [b[@"origEnd"] doubleValue];
        if (CGRectGetMaxY(f) >= s && CGRectGetMinY(f) <= e) {
            overlapBand = b;
            break;
        }
    }
    if (!overlapBand) {
        c.hidden = YES;
        c.alpha = 0.0;
        c.frame = CGRectMake(f.origin.x, 0.0, 0.1, 0.1);
        return c;
    }
    CGFloat delta = [overlapBand[@"delta"] doubleValue];
    CGFloat maxAllowed = [overlapBand[@"newEnd"] doubleValue] + 12.0;
    f.origin.y -= delta;
    if (CGRectGetMaxY(f) > maxAllowed) {
        f.size.height = MAX(0.1, maxAllowed - f.origin.y);
    }
    c.frame = f;
    return c;
}

static CGSize VKST_mosaicContentSize(UICollectionViewLayout *self, SEL _cmd) {
    CGSize sz = gOrigMosaicContentSize ? gOrigMosaicContentSize(self, _cmd) : CGSizeZero;
    if (!VKSTCleanMenuEnabled()) return sz;
    NSDictionary *st = objc_getAssociatedObject(self, "vkst_mosaic_state");
    NSNumber *ch = st[@"compactedHeight"];
    if (ch) return CGSizeMake(sz.width, MAX(ch.doubleValue, 1.0));
    return sz;
}

static NSArray<UICollectionViewLayoutAttributes *> *VKST_mosaicAttrsInRect(UICollectionViewLayout *self, SEL _cmd, CGRect rect) {
    if (!VKSTCleanMenuEnabled()) {
        return gOrigMosaicAttrsInRect ? gOrigMosaicAttrsInRect(self, _cmd, rect) : nil;
    }
    NSMutableDictionary *st = objc_getAssociatedObject(self, "vkst_mosaic_state");
    if (!st) {
        return gOrigMosaicAttrsInRect ? gOrigMosaicAttrsInRect(self, _cmd, rect) : nil;
    }
    NSArray<UICollectionViewLayoutAttributes *> *cached = st[@"cachedAttrs"];
    if (!cached && gOrigMosaicAttrsInRect) {
        CGFloat origH = [st[@"origHeight"] doubleValue];
        CGFloat w = MAX(CGRectGetWidth(self.collectionView.bounds), MAX(rect.size.width, 430.0));
        CGRect queryRect = CGRectMake(0.0, -50.0, w, MAX(origH + 60.0, CGRectGetMaxY(rect) + 200.0));
        NSArray<UICollectionViewLayoutAttributes *> *orig = gOrigMosaicAttrsInRect(self, _cmd, queryRect);
        if (orig) {
            NSMutableArray<UICollectionViewLayoutAttributes *> *built = [NSMutableArray arrayWithCapacity:orig.count];
            for (UICollectionViewLayoutAttributes *a in orig) {
                UICollectionViewLayoutAttributes *t = VKSTTransformMosaicAttr(a, st);
                if (!t.hidden) [built addObject:t];
            }
            st[@"cachedAttrs"] = built;
            cached = built;
        }
    }
    if (!cached) return nil;
    NSMutableArray<UICollectionViewLayoutAttributes *> *out = [NSMutableArray arrayWithCapacity:16];
    for (UICollectionViewLayoutAttributes *a in cached) {
        if (CGRectIntersectsRect(a.frame, rect)) {
            [out addObject:[a copy]];
        }
    }
    return out;
}

static UICollectionViewLayoutAttributes *VKST_mosaicAttrsAtIndexPath(UICollectionViewLayout *self, SEL _cmd, NSIndexPath *indexPath) {
    UICollectionViewLayoutAttributes *a = gOrigMosaicAttrsAtIndexPath ? gOrigMosaicAttrsAtIndexPath(self, _cmd, indexPath) : nil;
    if (!VKSTCleanMenuEnabled() || !a) return a;
    NSDictionary *st = objc_getAssociatedObject(self, "vkst_mosaic_state");
    return st ? VKSTTransformMosaicAttr(a, st) : a;
}

static UICollectionViewLayoutAttributes *VKST_mosaicAttrsForSupp(UICollectionViewLayout *self, SEL _cmd, NSString *kind, NSIndexPath *indexPath) {
    UICollectionViewLayoutAttributes *a = gOrigMosaicAttrsForSupp ? gOrigMosaicAttrsForSupp(self, _cmd, kind, indexPath) : nil;
    if (!VKSTCleanMenuEnabled() || !a) return a;
    NSDictionary *st = objc_getAssociatedObject(self, "vkst_mosaic_state");
    return st ? VKSTTransformMosaicAttr(a, st) : a;
}

static UICollectionViewLayoutAttributes *VKST_mosaicAttrsForDeco(UICollectionViewLayout *self, SEL _cmd, NSString *kind, NSIndexPath *indexPath) {
    UICollectionViewLayoutAttributes *a = gOrigMosaicAttrsForDeco ? gOrigMosaicAttrsForDeco(self, _cmd, kind, indexPath) : nil;
    if (!VKSTCleanMenuEnabled() || !a) return a;
    NSDictionary *st = objc_getAssociatedObject(self, "vkst_mosaic_state");
    return st ? VKSTTransformMosaicAttr(a, st) : a;
}

static id (*gOrigServiceLocatorInit)(id, SEL) = NULL;
static id VKST_ServiceLocatorInit(id self, SEL _cmd) {
    id res = gOrigServiceLocatorInit ? gOrigServiceLocatorInit(self, _cmd) : self;
    if (res && gServiceLocators) {
        @synchronized(gServiceLocators) {
            [gServiceLocators addObject:res];
        }
    }
    return res;
}

static id (*gOrigFeedCacheInit)(id, SEL, id, id, id, id) = NULL;
static id VKST_FeedCacheInit(id self, SEL _cmd, id cfg, id ident, id viewed, id parser) {
    id res = gOrigFeedCacheInit ? gOrigFeedCacheInit(self, _cmd, cfg, ident, viewed, parser) : self;
    if (res && gFeedCaches) {
        @synchronized(gFeedCaches) {
            [gFeedCaches addObject:res];
        }
    }
    return res;
}

static void VKSTApplyCleanMenu(UIScrollView *sv) {
    if (!sv) return;
    objc_setAssociatedObject(sv, "vkst_is_menu_sv", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat maxY = 0;
    CGFloat anchorY = 0;
    NSInteger rows = 0;
    for (UIView *sub in sv.subviews) {
        if (sub.bounds.size.width <= 12 && [sub isKindOfClass:[UIImageView class]]) continue;
        CGRect f = sub.frame;
        if (f.size.height < 16 || f.size.height > 700 || f.size.width < 60) continue;
        if (VKSTSubHasServiceLabel(sub, 0)) {
            rows++;
            CGFloat bottom = CGRectGetMaxY(f);
            if (bottom > maxY) maxY = bottom;
            if (VKSTSubHasAnchorLabel(sub, 0) && bottom > anchorY) anchorY = bottom;
        }
    }
    CGFloat cutoffY = (anchorY > 80.0) ? anchorY : ((rows >= 3 && maxY > 100.0) ? maxY : 0.0);
    if (cutoffY <= 0.0) {
        NSNumber *saved = objc_getAssociatedObject(sv, "vkst_menu_cutoff_y");
        if (saved) cutoffY = saved.doubleValue;
    }
    if (cutoffY <= 0.0) return;
    NSNumber *prev = objc_getAssociatedObject(sv, "vkst_menu_cutoff_y");
    objc_setAssociatedObject(sv, "vkst_menu_cutoff_y", @(cutoffY), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSInteger hiddenCnt = 0;
    for (UIView *sub in sv.subviews) {
        if (sub.bounds.size.width <= 12 && [sub isKindOfClass:[UIImageView class]]) continue;
        if (sub.frame.origin.y >= cutoffY - 2.0 || VKSTViewHasWidgetSettingsText(sub, 0)) {
            sub.hidden = YES;
            sub.alpha = 0.0;
            sub.userInteractionEnabled = NO;
            hiddenCnt++;
        } else {
            sub.hidden = NO;
            sub.alpha = 1.0;
            sub.userInteractionEnabled = YES;
        }
    }
    if (sv.contentSize.height > cutoffY + 32.0) {
        sv.contentSize = CGSizeMake(sv.contentSize.width, cutoffY + 24.0);
    }
    if (!prev || fabs(prev.doubleValue - cutoffY) > 1.0) {
        VKSTLog(@"MENU", @"ui clean sv=%@ cutoff=%.0f anchor=%.0f rows=%ld hidden=%ld/%lu", NSStringFromClass(sv.class), (double)cutoffY, (double)anchorY, (long)rows, (long)hiddenCnt, (unsigned long)sv.subviews.count);
    }
}

static BOOL VKSTIsHiddenMenuClass(Class cls) {
    if (!cls) return NO;
    NSNumber *cached = objc_getAssociatedObject(cls, "vkst_cls_hidden_menu");
    if (cached) return cached.boolValue;
    BOOL hidden = VKSTIsHiddenMenuClassName(NSStringFromClass(cls));
    objc_setAssociatedObject(cls, "vkst_cls_hidden_menu", @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return hidden;
}

static void (*gOrigColViewLayoutSubviews)(id, SEL) = NULL;
static void VKST_colViewLayoutSubviews(UICollectionView *self, SEL _cmd) {
    if (gOrigColViewLayoutSubviews) gOrigColViewLayoutSubviews(self, _cmd);
    if (VKSTIsShowcaseCollectionView(self)) {
        if (gShowcaseColViews) {
            @synchronized(gShowcaseColViews) {
                [gShowcaseColViews addObject:self];
            }
        }
        BOOL clean = VKSTCleanMenuEnabled();
        NSMutableDictionary<NSIndexPath *, NSString *> *cellMap = objc_getAssociatedObject(self, "vkst_cell_classes");
        if (!cellMap) {
            cellMap = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(self, "vkst_cell_classes", cellMap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL needRelayout = NO;
        for (UICollectionViewCell *cell in self.visibleCells) {
            Class cellCls = cell.class;
            BOOL isHiddenCls = VKSTIsHiddenMenuClass(cellCls);
            NSIndexPath *ip = [self indexPathForCell:cell];
            if (ip) {
                NSString *cname = NSStringFromClass(cellCls);
                if (![cellMap[ip] isEqualToString:cname]) {
                    cellMap[ip] = cname;
                    if (isHiddenCls) needRelayout = YES;
                }
            }
            if (isHiddenCls) {
                cell.hidden = clean;
                cell.alpha = clean ? 0.0 : 1.0;
                cell.userInteractionEnabled = !clean;
            } else {
                cell.hidden = NO;
                cell.alpha = 1.0;
                cell.userInteractionEnabled = YES;
            }
        }
        for (UIView *sub in self.subviews) {
            if (([sub isKindOfClass:[UICollectionReusableView class]] && VKSTIsHiddenMenuClass(sub.class)) ||
                VKSTViewHasWidgetSettingsText(sub, 0)) {
                sub.hidden = clean;
                sub.alpha = clean ? 0.0 : 1.0;
                sub.userInteractionEnabled = !clean;
            }
        }
        if (clean && needRelayout) {
            __weak UICollectionView *wcv = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [wcv.collectionViewLayout invalidateLayout];
            });
        }
        return;
    }
    if (VKSTCleanMenuEnabled() && objc_getAssociatedObject(self, "vkst_is_menu_sv")) {
        VKSTApplyCleanMenu(self);
    }
}

static void VKSTCleanMenuIfNeeded(UIViewController *vc) {
    if (!VKSTCleanMenuEnabled() || !vc || !vc.isViewLoaded) return;
    NSString *cls = NSStringFromClass(vc.class);
    BOOL isSuperappVC = ([cls containsString:@"SuperappMenuViewController"] || [cls containsString:@"VKSAShowcaseMenuViewController"]);
    if (isSuperappVC) {
        if (!gDidClearShowcaseCacheOnce) {
            gDidClearShowcaseCacheOnce = YES;
            NSArray *locs = nil;
            if (gServiceLocators) {
                @synchronized(gServiceLocators) {
                    locs = [gServiceLocators allObjects];
                }
            }
            for (id loc in locs) {
                SEL selRefresh = NSSelectorFromString(@"clearShowcaseCacheAndRequestUpdate");
                if ([loc respondsToSelector:selRefresh]) ((void (*)(id, SEL))objc_msgSend)(loc, selRefresh);
            }
        }
        NSArray *cvs = nil;
        if (gShowcaseColViews) {
            @synchronized(gShowcaseColViews) {
                cvs = [gShowcaseColViews allObjects];
            }
        }
        for (UICollectionView *cv in cvs) {
            [cv.collectionViewLayout invalidateLayout];
            [cv setNeedsLayout];
        }
        return;
    }

    NSString *title = (vc.navigationItem.title.length > 0 ? vc.navigationItem.title : vc.title) ?: @"";
    BOOL titleOK = [title isEqualToString:@"Меню"] || [title isEqualToString:@"Menu"] ||
                   [title isEqualToString:@"Сервисы"] || [title isEqualToString:@"Services"];
    if (!titleOK && VKSTIsSkippableUIHierarchyClass(cls.lowercaseString)) return;
    BOOL headerOK = titleOK || VKSTHasMenuHeader(vc.view, vc.view, 0);
    if (!headerOK) return;

    NSMutableSet *f = [NSMutableSet set];
    VKSTCollectMenuLabels(vc.view, f, 0);
    if (f.count < 4) {
        VKSTLog(@"MENU", @"vc=%@ matched header but labels=%lu", cls, (unsigned long)f.count);
        return;
    }
    UIScrollView *sv = VKSTFindMenuScrollView(vc.view, 0);
    VKSTLog(@"MENU", @"vc=%@ labels=%lu sv=%@", cls, (unsigned long)f.count, sv ? NSStringFromClass(sv.class) : @"nil");
    VKSTApplyCleanMenu(sv);
    __weak UIViewController *weakVC = vc;
    for (NSNumber *delay in @[@0.15, @0.5, @1.2]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakVC && VKSTCleanMenuEnabled()) VKSTApplyCleanMenu(VKSTFindMenuScrollView(weakVC.view, 0));
        });
    }
}

static BOOL VKSTIsDialogScreen(UIViewController *vc) {
    if (!vc || [vc isKindOfClass:[UINavigationController class]] || [vc isKindOfClass:[UITabBarController class]]) return NO;
    NSString *cls = NSStringFromClass(vc.class).lowercaseString;
    BOOL nameMatch = ([cls containsString:@"dialog"] || [cls containsString:@"conversation"] ||
                      [cls containsString:@"chat"] || [cls containsString:@"imhistory"]);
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
            navEye = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"eye"]
                                                      style:UIBarButtonItemStylePlain
                                                     target:[VKSTSettingsInjector shared]
                                                     action:@selector(markDialogReadFromSender:)];
            navEye.accessibilityLabel = @"Отметить прочитанным";
            objc_setAssociatedObject(vc, "vkst_dialog_nav_eye", navEye, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSArray<UIBarButtonItem *> *curItems = vc.navigationItem.rightBarButtonItems;
        if (![curItems containsObject:navEye]) {
            NSMutableArray *items = curItems ? [curItems mutableCopy] : [NSMutableArray array];
            [items insertObject:navEye atIndex:0];
            vc.navigationItem.rightBarButtonItems = items;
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
            btn.userInteractionEnabled = YES;
            btn.layer.zPosition = 9999;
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
        floatEye.userInteractionEnabled = YES;
        floatEye.layer.zPosition = 9999;
        [vc.view bringSubviewToFront:floatEye];
    }
}

static void VKSTShowWelcomeOrPostLoginIfNeeded(UIViewController *host) {
    static BOOL showing = NO;
    if (showing || !host || !host.view.window || host.isBeingDismissed || host.presentedViewController) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL welcomeDone = [ud boolForKey:kPrefWelcomeShown];
    BOOL postLoginDone = [ud boolForKey:kPrefPostLoginShown];
    if (welcomeDone && postLoginDone) return;

    if (!welcomeDone) {
        showing = YES;
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"VK Mod v1.3.5"
                                                                    message:@"Мод для ВКонтакте: невидимка (нечиталка и неписалка), музыка со скачиванием и загрузкой в Яндекс Музыку, настройка вкладок, без рекламы и телеметрии.\n\nАвтор: alexl2004 (github.com/alexl2004games)"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"Продолжить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            showing = NO;
        }]];
        __weak UIViewController *weakHost = host;
        __weak UIAlertController *weakAc = ac;
        [host presentViewController:ac animated:YES completion:^{
            if (weakHost && weakHost.presentedViewController == weakAc) {
                [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kPrefWelcomeShown];
            } else {
                showing = NO;
            }
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!weakAc || weakAc.presentingViewController == nil) showing = NO;
        });
        return;
    }

    if (!postLoginDone && (gMainTabController != nil || gOriginalTabKeys.count >= 2)) {
        showing = YES;
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Настройки мода"
                                                                    message:@"Настройки мода открываются долгим нажатием на нижнюю панель (а также через «Настройки» VK)."
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"Понятно" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            showing = NO;
        }]];
        __weak UIViewController *weakHost = host;
        __weak UIAlertController *weakAc = ac;
        [host presentViewController:ac animated:YES completion:^{
            if (weakHost && weakHost.presentedViewController == weakAc) {
                [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kPrefPostLoginShown];
            } else {
                showing = NO;
            }
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!weakAc || weakAc.presentingViewController == nil) showing = NO;
        });
    }
}

static BOOL VKSTIsDescendantOfUnifiedMusicTab(UIViewController *vc) {
    if (!vc || !gUnifiedMusicTab) return NO;
    UIViewController *cur = vc;
    NSInteger depth = 0;
    while (cur && depth < 16) {
        if (cur == gUnifiedMusicTab || cur == gUnifiedMusicTab.originalMusicController) return YES;
        cur = cur.parentViewController;
        depth++;
    }
    return NO;
}

static BOOL VKSTIsPlaylistOrMusicScreen(UIViewController *vc) {
    if (!vc || [vc isKindOfClass:[UINavigationController class]] || [vc isKindOfClass:[UITabBarController class]]) return NO;
    NSString *cls = NSStringFromClass(vc.class).lowercaseString;
    if ([cls containsString:@"player"] || [cls containsString:@"mini"] || [cls containsString:@"alert"] || [cls containsString:@"sheet"]) return NO;
    return ([cls containsString:@"playlist"] || [cls containsString:@"album"] || [cls containsString:@"tracklist"] || [cls containsString:@"audio"] || [cls containsString:@"music"]);
}

static void VKSTUpdateMusicFloatBackButton(UIViewController *vc) {
    if (!vc || !vc.isViewLoaded) return;
    UIButton *floatBack = objc_getAssociatedObject(vc, "vkst_music_float_back");
    BOOL insideUnified = VKSTIsDescendantOfUnifiedMusicTab(vc);
    BOOL navBarHidden = (!vc.navigationController ||
                         vc.navigationController.navigationBarHidden ||
                         vc.navigationController.navigationBar.hidden ||
                         vc.navigationController.navigationBar.alpha < 0.1);
    BOOL canPop = (vc.navigationController != nil && vc.navigationController.viewControllers.count > 1);
    if (insideUnified || !canPop || !navBarHidden) {
        if (floatBack) floatBack.hidden = YES;
        return;
    }
    gLastMusicPushedVC = vc;
    if (!floatBack) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
        [btn setImage:[UIImage systemImageNamed:@"chevron.left" withConfiguration:cfg] forState:UIControlStateNormal];
        btn.tintColor = [UIColor labelColor];
        btn.backgroundColor = [[UIColor secondarySystemBackgroundColor] colorWithAlphaComponent:0.92];
        btn.layer.cornerRadius = 18;
        btn.accessibilityLabel = @"Назад";
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        btn.userInteractionEnabled = YES;
        btn.layer.zPosition = 9999;
        [btn addTarget:[VKSTSettingsInjector shared]
                action:@selector(popMusicScreenFromSender:)
      forControlEvents:UIControlEventTouchUpInside];
        [vc.view addSubview:btn];
        [NSLayoutConstraint activateConstraints:@[
            [btn.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor constant:8],
            [btn.leadingAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.leadingAnchor constant:12],
            [btn.widthAnchor constraintEqualToConstant:36],
            [btn.heightAnchor constraintEqualToConstant:36]
        ]];
        objc_setAssociatedObject(vc, "vkst_music_float_back", btn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        floatBack = btn;
    }
    floatBack.hidden = NO;
    floatBack.userInteractionEnabled = YES;
    floatBack.layer.zPosition = 9999;
    [vc.view bringSubviewToFront:floatBack];
}

static void VKSTScheduleUnifiedMusicBackUpdate(void) {
    if (!gUnifiedMusicTab) return;
    if ([NSThread isMainThread]) {
        [gUnifiedMusicTab updateHeaderBackButton];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [gUnifiedMusicTab updateHeaderBackButton];
    });
    for (NSNumber *delay in @[@0.15, @0.45]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [gUnifiedMusicTab updateHeaderBackButton];
        });
    }
}

static BOOL VKSTClassHasOwnMethod(Class cls, SEL sel) {
    if (!cls || !sel) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    Class sup = class_getSuperclass(cls);
    if (!sup) return YES;
    Method sm = class_getInstanceMethod(sup, sel);
    return (!sm || method_getImplementation(m) != method_getImplementation(sm));
}

static void (*gOrigVCViewDidAppear)(id, SEL, BOOL) = NULL;
static void VKST_vcViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    if (gOrigVCViewDidAppear) gOrigVCViewDidAppear(self, _cmd, animated);
    if (!gDidAttachDockRecognizer) VKSTAttachDockTapIfNeeded();
    if (gUnifiedMusicTab) {
        [gUnifiedMusicTab updateHeaderBackButton];
    }
    if (!self.isViewLoaded || self.view.bounds.size.height < 300) return;
    NSString *cls = NSStringFromClass(self.class);
    if ([cls hasPrefix:@"UI"] || [cls hasPrefix:@"_UI"] || [cls hasPrefix:@"VKST"] || [cls hasPrefix:@"VKStealth"]) return;
    VKSTShowWelcomeOrPostLoginIfNeeded(self);
    if (VKSTIsVKSettingsScreen(self)) {
        VKSTInjectIntoSettingsScreen(self);
    } else if (VKSTIsPlaylistOrMusicScreen(self)) {
        VKSTUpdateMusicFloatBackButton(self);
    } else {
        VKSTCleanMenuIfNeeded(self);
    }
}

static void (*gOrigVCViewDidLayoutSubviews)(id, SEL) = NULL;
static void VKST_vcViewDidLayoutSubviews(UIViewController *self, SEL _cmd) {
    if (gOrigVCViewDidLayoutSubviews) gOrigVCViewDidLayoutSubviews(self, _cmd);
    if (!self.isViewLoaded) return;
    UIView *floatBack = objc_getAssociatedObject(self, "vkst_music_float_back");
    if ([floatBack isKindOfClass:[UIView class]] && !floatBack.hidden && floatBack.superview == self.view) {
        floatBack.layer.zPosition = 9999;
        [self.view bringSubviewToFront:floatBack];
    }
    UIView *newDesignBtn = objc_getAssociatedObject(self, "vkst_newdesign_btn");
    if ([newDesignBtn isKindOfClass:[UIView class]] && !newDesignBtn.hidden && newDesignBtn.superview == self.view) {
        [self.view bringSubviewToFront:newDesignBtn];
    }
}

static CGSize VKST_mosaicContentSizeFooterSafe(UICollectionViewLayout *self, SEL _cmd) {
    CGSize sz = VKST_mosaicContentSize(self, _cmd);
    if (VKSTCleanMenuEnabled() && !objc_getAssociatedObject(self, "vkst_mosaic_state")) {
        NSNumber *clipH = objc_getAssociatedObject(self, "vkst_mosaic_footer_clip");
        if ([clipH isKindOfClass:[NSNumber class]] && clipH.doubleValue > 1.0 && sz.height > clipH.doubleValue) {
            sz.height = clipH.doubleValue;
        }
    }
    return sz;
}

static NSArray<UICollectionViewLayoutAttributes *> *VKST_mosaicAttrsInRectFooterSafe(UICollectionViewLayout *self, SEL _cmd, CGRect rect) {
    NSArray<UICollectionViewLayoutAttributes *> *arr = VKST_mosaicAttrsInRect(self, _cmd, rect);
    if (!VKSTCleanMenuEnabled() || arr.count == 0) return arr;
    BOOL needsMut = NO;
    for (UICollectionViewLayoutAttributes *a in arr) {
        if (a.representedElementCategory == UICollectionElementCategorySupplementaryView &&
            VKSTIsHiddenSupplementaryKind(a.representedElementKind) && (!a.hidden || a.alpha > 0.01)) {
            needsMut = YES;
            break;
        }
    }
    if (!needsMut) return arr;
    NSMutableArray<UICollectionViewLayoutAttributes *> *out = [NSMutableArray arrayWithCapacity:arr.count];
    for (UICollectionViewLayoutAttributes *a in arr) {
        if (a.representedElementCategory == UICollectionElementCategorySupplementaryView &&
            VKSTIsHiddenSupplementaryKind(a.representedElementKind)) {
            UICollectionViewLayoutAttributes *c = [a copy];
            c.hidden = YES;
            c.alpha = 0.0;
            c.frame = CGRectMake(a.frame.origin.x, 0.0, 0.1, 0.1);
            [out addObject:c];
        } else {
            [out addObject:a];
        }
    }
    return out;
}

static UICollectionViewLayoutAttributes *VKST_mosaicAttrsForSuppFooterSafe(UICollectionViewLayout *self, SEL _cmd, NSString *kind, NSIndexPath *indexPath) {
    UICollectionViewLayoutAttributes *a = VKST_mosaicAttrsForSupp(self, _cmd, kind, indexPath);
    if (a && VKSTCleanMenuEnabled() && VKSTIsHiddenSupplementaryKind(kind)) {
        UICollectionViewLayoutAttributes *c = [a copy];
        c.hidden = YES;
        c.alpha = 0.0;
        c.frame = CGRectMake(a.frame.origin.x, 0.0, 0.1, 0.1);
        return c;
    }
    return a;
}

static NSMutableDictionary<NSString *, NSValue *> *gOrigWidgetFooterVoidMap = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigWidgetFooterSetHiddenMap = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigWidgetFooterSetAlphaMap = nil;
static void (*gOrigShowcaseVCViewWillLayout)(id, SEL) = NULL;

static void VKST_widgetFooterVoidHook(UIView *self, SEL _cmd) {
    IMP orig = VKSTLookupOrigIMP(gOrigWidgetFooterVoidMap, self, _cmd);
    if (orig && orig != (IMP)VKST_widgetFooterVoidHook) ((void (*)(id, SEL))orig)(self, _cmd);
    if (VKSTCleanMenuEnabled()) {
        self.hidden = YES;
        self.alpha = 0.0;
        self.userInteractionEnabled = NO;
    }
}

static void VKST_widgetFooterSetHidden(UIView *self, SEL _cmd, BOOL hidden) {
    IMP orig = VKSTLookupOrigIMP(gOrigWidgetFooterSetHiddenMap, self, _cmd);
    if (VKSTCleanMenuEnabled()) {
        hidden = YES;
        self.userInteractionEnabled = NO;
    }
    if (orig && orig != (IMP)VKST_widgetFooterSetHidden) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, hidden);
}

static void VKST_widgetFooterSetAlpha(UIView *self, SEL _cmd, CGFloat alpha) {
    IMP orig = VKSTLookupOrigIMP(gOrigWidgetFooterSetAlphaMap, self, _cmd);
    if (VKSTCleanMenuEnabled()) alpha = 0.0;
    if (orig && orig != (IMP)VKST_widgetFooterSetAlpha) ((void (*)(id, SEL, CGFloat))orig)(self, _cmd, alpha);
}

static void VKST_showcaseVCViewWillLayout(UIViewController *self, SEL _cmd) {
    if (gOrigShowcaseVCViewWillLayout && gOrigShowcaseVCViewWillLayout != VKST_showcaseVCViewWillLayout) {
        gOrigShowcaseVCViewWillLayout(self, _cmd);
    }
    VKSTCleanMenuIfNeeded(self);
    if (VKSTCleanMenuEnabled() && self.isViewLoaded) {
        for (UIView *sub in self.view.subviews) {
            if (VKSTViewHasWidgetSettingsText(sub, 0)) {
                sub.hidden = YES;
                sub.alpha = 0.0;
                sub.userInteractionEnabled = NO;
            }
        }
    }
}

static void VKSTNoop0(id self, SEL _cmd) {}
static void VKSTNoop1(id self, SEL _cmd, id a) {}
static void VKSTNoop2(id self, SEL _cmd, id a, id b) {}
static BOOL VKSTNo(id self, SEL _cmd) { return NO; }

#pragma mark - Constructor

static void VKSTCleanupStaleTempFiles(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *tmp = NSTemporaryDirectory();
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:tmp error:nil];
        NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-600];
        for (NSString *name in items) {
            if (!([name hasPrefix:@"vkst_clean_"] || [name hasPrefix:@"vkst_in_"] || [name hasPrefix:@"vkst_img_"])) continue;
            NSString *full = [tmp stringByAppendingPathComponent:name];
            NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
            NSDate *mod = attrs[NSFileModificationDate];
            if (!mod || [mod compare:cutoff] == NSOrderedAscending) {
                [fm removeItemAtPath:full error:nil];
            }
        }
    });
}

static BOOL VKSTIsAppTransitionInactive(void) {
    if (__atomic_load_n(&gAppIsInactive, __ATOMIC_ACQUIRE)) return YES;
    if ([NSThread isMainThread]) {
        return [UIApplication sharedApplication].applicationState == UIApplicationStateInactive;
    }
    return NO;
}

static BOOL VKSTHasAudibleTrackedPlayer(void) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gSnapshotBgPlayers) {
        NSArray<AVPlayer *> *snapCopy = nil;
        @synchronized(gSnapshotBgPlayers) {
            if (now < gBgProtectUntil && gSnapshotBgPlayers.count > 0) return YES;
            snapCopy = [gSnapshotBgPlayers allObjects];
        }
        for (AVPlayer *p in snapCopy) {
            if (p && p.rate > 0.01f && !p.muted && p.volume > 0.01f) {
                return YES;
            }
        }
    }
    if (!gTrackedAVPlayers) return NO;
    NSArray<AVPlayer *> *allCopy = nil;
    @synchronized(gTrackedAVPlayers) {
        allCopy = [gTrackedAVPlayers allObjects];
    }
    for (AVPlayer *p in allCopy) {
        if (p && p.rate > 0.01f && !p.muted && p.volume > 0.01f) {
            return YES;
        }
    }
    return NO;
}

static void VKSTEnsurePlaybackAudioSession(void) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSString *cat = session.category;
    if ([cat isEqualToString:AVAudioSessionCategoryPlayAndRecord] ||
        [cat isEqualToString:AVAudioSessionCategoryRecord]) {
        return;
    }
    if ([cat isEqualToString:AVAudioSessionCategoryPlayback] &&
        (session.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers) == 0) {
        return;
    }
    AVAudioSessionMode mode = session.mode ?: AVAudioSessionModeDefault;
    AVAudioSessionCategoryOptions opts = session.categoryOptions & ~AVAudioSessionCategoryOptionMixWithOthers;
    [session setCategory:AVAudioSessionCategoryPlayback mode:mode options:opts error:nil];
    [session setActive:YES error:nil];
}

static BOOL VKSTPlayerHasActivePiP(AVPlayer *player, AVPlayerLayer *layer) {
    if (!gTrackedPiPControllers) return NO;
    SEL selActive = NSSelectorFromString(@"isPictureInPictureActive");
    SEL selLayer = NSSelectorFromString(@"playerLayer");
    SEL selContentSource = NSSelectorFromString(@"contentSource");
    @synchronized(gTrackedPiPControllers) {
        for (id pip in gTrackedPiPControllers) {
            if (!pip || ![pip respondsToSelector:selActive]) continue;
            BOOL active = ((BOOL (*)(id, SEL))objc_msgSend)(pip, selActive);
            if (!active) continue;
            if (!layer && !player) return YES;
            id pipLayer = [pip respondsToSelector:selLayer] ? ((id (*)(id, SEL))objc_msgSend)(pip, selLayer) : nil;
            if (!pipLayer && [pip respondsToSelector:selContentSource]) {
                id cs = ((id (*)(id, SEL))objc_msgSend)(pip, selContentSource);
                if (cs && [cs respondsToSelector:selLayer]) {
                    pipLayer = ((id (*)(id, SEL))objc_msgSend)(cs, selLayer);
                }
            }
            if (layer && pipLayer == layer) return YES;
            if (player && [pipLayer isKindOfClass:[AVPlayerLayer class]] && ((AVPlayerLayer *)pipLayer).player == player) return YES;
        }
    }
    return NO;
}

static BOOL (*gOrigAudioSessionSetCatErr)(id, SEL, AVAudioSessionCategory, NSError * __autoreleasing *) = NULL;
static BOOL (*gOrigAudioSessionSetCatOptErr)(id, SEL, AVAudioSessionCategory, AVAudioSessionCategoryOptions, NSError * __autoreleasing *) = NULL;
static BOOL (*gOrigAudioSessionSetCatModeOptErr)(id, SEL, AVAudioSessionCategory, AVAudioSessionMode, AVAudioSessionCategoryOptions, NSError * __autoreleasing *) = NULL;
static BOOL (*gOrigAudioSessionSetActiveErr)(id, SEL, BOOL, NSError * __autoreleasing *) = NULL;
static BOOL (*gOrigAudioSessionSetActiveOptErr)(id, SEL, BOOL, AVAudioSessionSetActiveOptions, NSError * __autoreleasing *) = NULL;

static void (*gOrigAVPlayerPlay)(id, SEL) = NULL;
static void (*gOrigAVPlayerPause)(id, SEL) = NULL;
static void (*gOrigAVPlayerSetRate)(id, SEL, float) = NULL;
static void (*gOrigAVPlayerPlayImmediatelyAtRate)(id, SEL, float) = NULL;
static void (*gOrigAVPlayerLayerSetPlayer)(id, SEL, AVPlayer *) = NULL;
static id (*gOrigPiPInitWithLayer)(id, SEL, id) = NULL;
static id (*gOrigPiPInitWithContent)(id, SEL, id) = NULL;

static BOOL VKSTShouldProtectAudioSession(void) {
    if (!VKSTBgPlaybackEnabled()) return NO;
    return __atomic_load_n(&gAppInBackground, __ATOMIC_ACQUIRE) ||
           __atomic_load_n(&gAppIsInactive, __ATOMIC_ACQUIRE) ||
           (CFAbsoluteTimeGetCurrent() < gBgProtectUntil) ||
           VKSTHasAudibleTrackedPlayer();
}

static AVAudioSessionCategory VKSTUpgradeAudioCategoryIfNeeded(AVAudioSessionCategory cat) {
    if (!VKSTShouldProtectAudioSession()) return cat;
    if ([cat isEqualToString:AVAudioSessionCategoryAmbient] ||
        [cat isEqualToString:AVAudioSessionCategorySoloAmbient]) {
        return AVAudioSessionCategoryPlayback;
    }
    return cat;
}

static AVAudioSessionCategoryOptions VKSTAdjustAudioOptionsIfNeeded(AVAudioSessionCategoryOptions opts, AVAudioSessionCategory cat) {
    if (VKSTShouldProtectAudioSession() && [cat isEqualToString:AVAudioSessionCategoryPlayback]) {
        return opts & ~AVAudioSessionCategoryOptionMixWithOthers;
    }
    return opts;
}

static BOOL VKST_AudioSessionSetCatErr(AVAudioSession *self, SEL _cmd, AVAudioSessionCategory cat, NSError * __autoreleasing *err) {
    return gOrigAudioSessionSetCatErr(self, _cmd, VKSTUpgradeAudioCategoryIfNeeded(cat), err);
}

static BOOL VKST_AudioSessionSetCatOptErr(AVAudioSession *self, SEL _cmd, AVAudioSessionCategory cat, AVAudioSessionCategoryOptions opts, NSError * __autoreleasing *err) {
    AVAudioSessionCategory upCat = VKSTUpgradeAudioCategoryIfNeeded(cat);
    return gOrigAudioSessionSetCatOptErr(self, _cmd, upCat, VKSTAdjustAudioOptionsIfNeeded(opts, upCat), err);
}

static BOOL VKST_AudioSessionSetCatModeOptErr(AVAudioSession *self, SEL _cmd, AVAudioSessionCategory cat, AVAudioSessionMode mode, AVAudioSessionCategoryOptions opts, NSError * __autoreleasing *err) {
    AVAudioSessionCategory upCat = VKSTUpgradeAudioCategoryIfNeeded(cat);
    return gOrigAudioSessionSetCatModeOptErr(self, _cmd, upCat, mode, VKSTAdjustAudioOptionsIfNeeded(opts, upCat), err);
}

static BOOL VKSTShouldBlockAudioDeactivate(AVAudioSession *session, BOOL active) {
    if (active || !VKSTBgPlaybackEnabled()) return NO;
    BOOL shouldProtect = (CFAbsoluteTimeGetCurrent() < gBgProtectUntil) || VKSTHasAudibleTrackedPlayer();
    if (!shouldProtect) return NO;
    NSString *cur = session.category;
    if ([cur isEqualToString:AVAudioSessionCategoryPlayAndRecord] ||
        [cur isEqualToString:AVAudioSessionCategoryRecord]) {
        return NO;
    }
    return YES;
}

static BOOL VKST_AudioSessionSetActiveErr(AVAudioSession *self, SEL _cmd, BOOL active, NSError * __autoreleasing *err) {
    if (VKSTShouldBlockAudioDeactivate(self, active)) return YES;
    return gOrigAudioSessionSetActiveErr(self, _cmd, active, err);
}

static BOOL VKST_AudioSessionSetActiveOptErr(AVAudioSession *self, SEL _cmd, BOOL active, AVAudioSessionSetActiveOptions opts, NSError * __autoreleasing *err) {
    if (VKSTShouldBlockAudioDeactivate(self, active)) return YES;
    return gOrigAudioSessionSetActiveOptErr(self, _cmd, active, opts, err);
}

static void VKSTTrackAVPlayer(AVPlayer *p) {
    if (!p || !gTrackedAVPlayers) return;
    @synchronized(gTrackedAVPlayers) {
        if (gTrackedAVPlayers.count > 64) {
            NSMutableArray *toRemove = [NSMutableArray array];
            for (AVPlayer *existing in gTrackedAVPlayers) {
                if (existing != p && existing.rate < 0.01f && existing.currentItem == nil) {
                    [toRemove addObject:existing];
                }
            }
            for (AVPlayer *rm in toRemove) {
                [gTrackedAVPlayers removeObject:rm];
            }
        }
        [gTrackedAVPlayers addObject:p];
    }
}

static BOOL VKSTShouldBlockBgPauseForPlayer(AVPlayer *p) {
    if (!p || !VKSTBgPlaybackEnabled()) return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL isSnapshot = NO;
    if (gSnapshotBgPlayers) {
        @synchronized(gSnapshotBgPlayers) {
            isSnapshot = [gSnapshotBgPlayers containsObject:p];
        }
    }
    if (isSnapshot && now < gBgProtectUntil) {
        return YES;
    }
    if (VKSTIsAppTransitionInactive() && !p.muted && p.volume > 0.01f) {
        double lastPlay = [objc_getAssociatedObject(p, "vkst_last_play_time") doubleValue];
        if (p.rate > 0.01f || (lastPlay > 0 && (now - lastPlay) < 1.5)) {
            if (!gSnapshotBgPlayers) gSnapshotBgPlayers = [NSHashTable weakObjectsHashTable];
            @synchronized(gSnapshotBgPlayers) {
                [gSnapshotBgPlayers addObject:p];
            }
            if (now + 2.0 > gBgProtectUntil) gBgProtectUntil = now + 2.0;
            return YES;
        }
    }
    return NO;
}

static void VKST_AVPlayerPlay(AVPlayer *self, SEL _cmd) {
    VKSTTrackAVPlayer(self);
    objc_setAssociatedObject(self, "vkst_last_play_time", @(CFAbsoluteTimeGetCurrent()), OBJC_ASSOCIATION_RETAIN);
    if (VKSTBgPlaybackEnabled() && !self.muted && self.volume > 0.01f) {
        VKSTEnsurePlaybackAudioSession();
    }
    gOrigAVPlayerPlay(self, _cmd);
}

static void VKSTClearPlayerStopState(AVPlayer *p) {
    if (!p) return;
    if (objc_getAssociatedObject(p, "vkst_last_play_time") != nil) {
        objc_setAssociatedObject(p, "vkst_last_play_time", nil, OBJC_ASSOCIATION_ASSIGN);
    }
    if (gSnapshotBgPlayers) {
        @synchronized(gSnapshotBgPlayers) {
            [gSnapshotBgPlayers removeObject:p];
        }
    }
}

static void VKST_AVPlayerPause(AVPlayer *self, SEL _cmd) {
    if (VKSTShouldBlockBgPauseForPlayer(self)) return;
    VKSTClearPlayerStopState(self);
    gOrigAVPlayerPause(self, _cmd);
}

static void VKST_AVPlayerSetRate(AVPlayer *self, SEL _cmd, float rate) {
    if (rate > 0.01f) {
        VKSTTrackAVPlayer(self);
        objc_setAssociatedObject(self, "vkst_last_play_time", @(CFAbsoluteTimeGetCurrent()), OBJC_ASSOCIATION_RETAIN);
        if (VKSTBgPlaybackEnabled() && !self.muted && self.volume > 0.01f) {
            VKSTEnsurePlaybackAudioSession();
        }
        gOrigAVPlayerSetRate(self, _cmd, rate);
        return;
    }
    if (VKSTShouldBlockBgPauseForPlayer(self)) return;
    VKSTClearPlayerStopState(self);
    gOrigAVPlayerSetRate(self, _cmd, rate);
}

static void VKST_AVPlayerPlayImmediatelyAtRate(AVPlayer *self, SEL _cmd, float rate) {
    if (rate > 0.01f) {
        VKSTTrackAVPlayer(self);
        objc_setAssociatedObject(self, "vkst_last_play_time", @(CFAbsoluteTimeGetCurrent()), OBJC_ASSOCIATION_RETAIN);
        if (VKSTBgPlaybackEnabled() && !self.muted && self.volume > 0.01f) {
            VKSTEnsurePlaybackAudioSession();
        }
    } else if (VKSTShouldBlockBgPauseForPlayer(self)) {
        return;
    } else {
        VKSTClearPlayerStopState(self);
    }
    gOrigAVPlayerPlayImmediatelyAtRate(self, _cmd, rate);
}

static void VKST_AVPlayerLayerSetPlayer(AVPlayerLayer *self, SEL _cmd, AVPlayer *player) {
    if (player) {
        if (gTrackedAVPlayerLayers) {
            @synchronized(gTrackedAVPlayerLayers) {
                if (gTrackedAVPlayerLayers.count > 64) {
                    NSMutableArray *toRemove = [NSMutableArray array];
                    for (AVPlayerLayer *existing in gTrackedAVPlayerLayers) {
                        if (existing != self && existing.superlayer == nil && existing.player == nil) {
                            [toRemove addObject:existing];
                        }
                    }
                    for (AVPlayerLayer *rm in toRemove) {
                        [gTrackedAVPlayerLayers removeObject:rm];
                    }
                }
                [gTrackedAVPlayerLayers addObject:self];
            }
        }
        VKSTTrackAVPlayer(player);
        if (player.rate > 0.01f) {
            objc_setAssociatedObject(player, "vkst_last_play_time", @(CFAbsoluteTimeGetCurrent()), OBJC_ASSOCIATION_RETAIN);
        }
        if (objc_getAssociatedObject(self, "vkst_bg_saved_player") != nil) {
            objc_setAssociatedObject(self, "vkst_bg_saved_player", nil, OBJC_ASSOCIATION_ASSIGN);
        }
    }
    gOrigAVPlayerLayerSetPlayer(self, _cmd, player);
}

static void VKSTConfigurePiPController(id inst) {
    if (!inst) return;
    if (gTrackedPiPControllers) {
        @synchronized(gTrackedPiPControllers) {
            [gTrackedPiPControllers addObject:inst];
        }
    }
    if (VKSTBgPlaybackEnabled()) {
        SEL selAuto = NSSelectorFromString(@"setCanStartPictureInPictureAutomaticallyFromInline:");
        if ([inst respondsToSelector:selAuto]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(inst, selAuto, YES);
        }
    }
}

static id VKST_PiPInitWithLayer(id self, SEL _cmd, id layer) {
    id inst = gOrigPiPInitWithLayer(self, _cmd, layer);
    VKSTConfigurePiPController(inst);
    return inst;
}

static id VKST_PiPInitWithContent(id self, SEL _cmd, id src) {
    id inst = gOrigPiPInitWithContent(self, _cmd, src);
    VKSTConfigurePiPController(inst);
    return inst;
}

static BOOL VKST_BgYesWhenEnabled(id self, SEL _cmd) {
    if (VKSTBgPlaybackEnabled()) return YES;
    IMP orig = VKSTLookupOrigIMP(gBgNoParamBoolMap, self, _cmd);
    if (orig) return ((BOOL (*)(id, SEL))orig)(self, _cmd);
    return NO;
}

static BOOL VKST_BgYesClassWhenEnabled(id self, SEL _cmd) {
    if (VKSTBgPlaybackEnabled()) return YES;
    IMP orig = VKSTLookupOrigIMP(gBgNoParamBoolMap, self, _cmd);
    if (orig) return ((BOOL (*)(id, SEL))orig)(self, _cmd);
    return NO;
}

static void VKST_BgSetBoolYesWhenEnabled(id self, SEL _cmd, BOOL val) {
    BOOL pass = VKSTBgPlaybackEnabled() ? YES : val;
    IMP orig = VKSTLookupOrigIMP(gBgSetBoolMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, pass);
}

static void VKST_BgVoid0WhenEnabled(id self, SEL _cmd) {
    if (VKSTBgPlaybackEnabled()) return;
    IMP orig = VKSTLookupOrigIMP(gBgVoid0Map, self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static void VKST_BgVoid1ObjWhenEnabled(id self, SEL _cmd, id a1) {
    if (VKSTBgPlaybackEnabled()) return;
    IMP orig = VKSTLookupOrigIMP(gBgVoid1ObjMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, a1);
}

static BOOL VKSTShouldBlockBgTransitionPause(void) {
    if (!VKSTBgPlaybackEnabled()) return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now < gBgProtectUntil && VKSTHasAudibleTrackedPlayer()) return YES;
    if (VKSTIsAppTransitionInactive() && VKSTHasAudibleTrackedPlayer()) {
        if (now + 2.0 > gBgProtectUntil) gBgProtectUntil = now + 2.0;
        return YES;
    }
    return NO;
}

static BOOL VKSTShouldKeepBgCommandCenter(void) {
    if (!VKSTBgPlaybackEnabled()) return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!(__atomic_load_n(&gAppInBackground, __ATOMIC_ACQUIRE) ||
          now < gBgProtectUntil ||
          VKSTIsAppTransitionInactive())) {
        return NO;
    }
    return VKSTHasAudibleTrackedPlayer();
}

static void VKST_BgTransitionVoid0(id self, SEL _cmd) {
    if (VKSTShouldBlockBgTransitionPause()) return;
    IMP orig = VKSTLookupOrigIMP(gBgVoid0Map, self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static void VKST_BgTransitionVoid1Obj(id self, SEL _cmd, id a1) {
    if (VKSTShouldBlockBgTransitionPause()) return;
    IMP orig = VKSTLookupOrigIMP(gBgVoid1ObjMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, a1);
}

static void VKST_BgTransitionSetPaused(id self, SEL _cmd, BOOL paused) {
    if (paused && VKSTShouldBlockBgTransitionPause()) return;
    IMP orig = VKSTLookupOrigIMP(gBgSetBoolMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, paused);
}

static void VKST_BgCommandVoid0(id self, SEL _cmd) {
    if (VKSTShouldKeepBgCommandCenter()) return;
    IMP orig = VKSTLookupOrigIMP(gBgVoid0Map, self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static void VKST_BgCommandSetPlaybackActive(id self, SEL _cmd, BOOL active) {
    if (!active && VKSTShouldKeepBgCommandCenter()) return;
    IMP orig = VKSTLookupOrigIMP(gBgSetBoolMap, self, _cmd);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, active);
}

static void (*gOrigBgAudioUpdatedSecs)(id, SEL, id, double) = NULL;
static void (*gOrigBgQueueDidPlayTime)(id, SEL, id, double) = NULL;
static NSInteger (*gOrigBgStreamingCount)(id, SEL) = NULL;

static void VKST_BgAudioUpdatedSecs(id self, SEL _cmd, id ap, double secs) {
    if (VKSTBgPlaybackEnabled()) return;
    if (gOrigBgAudioUpdatedSecs) gOrigBgAudioUpdatedSecs(self, _cmd, ap, secs);
}

static void VKST_BgQueueDidPlayTime(id self, SEL _cmd, id qc, double secs) {
    if (VKSTBgPlaybackEnabled()) return;
    if (gOrigBgQueueDidPlayTime) gOrigBgQueueDidPlayTime(self, _cmd, qc, secs);
}

static NSInteger VKST_BgStreamingCount(id self, SEL _cmd) {
    if (VKSTBgPlaybackEnabled()) return 0;
    return gOrigBgStreamingCount ? gOrigBgStreamingCount(self, _cmd) : 0;
}

static void VKSTCollectActivePlayersInto(NSMutableArray<AVPlayer *> *out, CFAbsoluteTime now) {
    if (!gTrackedAVPlayers || !out) return;
    NSArray<AVPlayer *> *allPlayers = nil;
    @synchronized(gTrackedAVPlayers) {
        allPlayers = [gTrackedAVPlayers allObjects];
    }
    for (AVPlayer *p in allPlayers) {
        if (!p || p.muted || p.volume <= 0.01f) continue;
        double lastPlay = [objc_getAssociatedObject(p, "vkst_last_play_time") doubleValue];
        if (p.rate > 0.01f || (lastPlay > 0 && (now - lastPlay) < 1.5)) {
            [out addObject:p];
        }
    }
}

static void VKSTHandleBgLifecycleWillResign(void) {
    __atomic_store_n(&gAppIsInactive, YES, __ATOMIC_RELEASE);
    if (!VKSTBgPlaybackEnabled() || !gTrackedAVPlayers) return;
    if (!gSnapshotBgPlayers) gSnapshotBgPlayers = [NSHashTable weakObjectsHashTable];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL keepExistingSnap = (!__atomic_load_n(&gAppInBackground, __ATOMIC_ACQUIRE) && now < gBgProtectUntil);
    NSMutableArray<AVPlayer *> *active = [NSMutableArray array];
    VKSTCollectActivePlayersInto(active, now);
    @synchronized(gSnapshotBgPlayers) {
        if (!keepExistingSnap) {
            [gSnapshotBgPlayers removeAllObjects];
        }
        for (AVPlayer *p in active) {
            [gSnapshotBgPlayers addObject:p];
        }
        if (gSnapshotBgPlayers.count > 0 && now + 2.0 > gBgProtectUntil) {
            gBgProtectUntil = now + 2.0;
        }
    }
}

static void VKSTResumeSnapshotPlayersIfNeeded(NSArray<AVPlayer *> *snap) {
    if (!__atomic_load_n(&gAppInBackground, __ATOMIC_ACQUIRE) || !VKSTBgPlaybackEnabled()) return;
    for (AVPlayer *p in snap) {
        BOOL stillProtected = NO;
        if (gSnapshotBgPlayers) {
            @synchronized(gSnapshotBgPlayers) {
                stillProtected = [gSnapshotBgPlayers containsObject:p];
            }
        }
        if (stillProtected && p.rate < 0.01f && !VKSTPlayerHasActivePiP(p, nil)) {
            VKSTEnsurePlaybackAudioSession();
            if (gOrigAVPlayerPlay) gOrigAVPlayerPlay(p, @selector(play));
            else [p play];
        }
    }
}

static void VKSTHandleBgLifecycleDidEnterBg(void) {
    BOOL alreadyInBg = __atomic_exchange_n(&gAppInBackground, YES, __ATOMIC_ACQ_REL);
    __atomic_store_n(&gAppIsInactive, NO, __ATOMIC_RELEASE);
    if (!VKSTBgPlaybackEnabled()) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!gSnapshotBgPlayers) gSnapshotBgPlayers = [NSHashTable weakObjectsHashTable];
    NSMutableArray<AVPlayer *> *extra = [NSMutableArray array];
    VKSTCollectActivePlayersInto(extra, now);
    @synchronized(gSnapshotBgPlayers) {
        for (AVPlayer *p in extra) {
            [gSnapshotBgPlayers addObject:p];
        }
    }
    NSArray<AVPlayerLayer *> *layers = nil;
    if (gTrackedAVPlayerLayers) {
        @synchronized(gTrackedAVPlayerLayers) {
            layers = [gTrackedAVPlayerLayers allObjects];
        }
    }
    NSArray<AVPlayer *> *snap = nil;
    @synchronized(gSnapshotBgPlayers) {
        snap = [gSnapshotBgPlayers allObjects];
    }
    for (AVPlayerLayer *layer in layers) {
        AVPlayer *lp = layer.player;
        if (!lp) continue;
        BOOL isAudible = ([snap containsObject:lp]) || (lp.rate > 0.01f && !lp.muted && lp.volume > 0.01f);
        if (isAudible && !VKSTPlayerHasActivePiP(lp, layer)) {
            objc_setAssociatedObject(layer, "vkst_bg_saved_player", lp, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (gOrigAVPlayerLayerSetPlayer) {
                gOrigAVPlayerLayerSetPlayer(layer, @selector(setPlayer:), nil);
            } else {
                layer.player = nil;
            }
        }
    }
    if (snap.count > 0) {
        if (now + 2.0 > gBgProtectUntil) gBgProtectUntil = now + 2.0;
        VKSTEnsurePlaybackAudioSession();
        for (AVPlayer *p in snap) {
            if (p.rate < 0.01f && !VKSTPlayerHasActivePiP(p, nil)) {
                if (gOrigAVPlayerPlay) gOrigAVPlayerPlay(p, @selector(play));
                else [p play];
            }
        }
        if (!alreadyInBg) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                VKSTResumeSnapshotPlayersIfNeeded(snap);
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.60 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                VKSTResumeSnapshotPlayersIfNeeded(snap);
            });
        }
    }
}

static void VKSTRestoreForegroundLayers(BOOL clearSnap) {
    __atomic_store_n(&gAppInBackground, NO, __ATOMIC_RELEASE);
    __atomic_store_n(&gAppIsInactive, NO, __ATOMIC_RELEASE);
    gBgProtectUntil = 0;
    if (gTrackedAVPlayerLayers) {
        NSArray<AVPlayerLayer *> *layers = nil;
        @synchronized(gTrackedAVPlayerLayers) {
            layers = [gTrackedAVPlayerLayers allObjects];
        }
        for (AVPlayerLayer *layer in layers) {
            AVPlayer *saved = objc_getAssociatedObject(layer, "vkst_bg_saved_player");
            if (saved) {
                if (gOrigAVPlayerLayerSetPlayer) {
                    gOrigAVPlayerLayerSetPlayer(layer, @selector(setPlayer:), saved);
                } else {
                    layer.player = saved;
                }
                objc_setAssociatedObject(layer, "vkst_bg_saved_player", nil, OBJC_ASSOCIATION_ASSIGN);
            }
        }
    }
    if (clearSnap && gSnapshotBgPlayers) {
        @synchronized(gSnapshotBgPlayers) {
            [gSnapshotBgPlayers removeAllObjects];
        }
    }
}

static void VKST_BgHookBool0Instance(Class cls, NSString *selName) {
    if (!cls) return;
    VKSTHookIntoMap(gBgNoParamBoolMut, cls, NSSelectorFromString(selName), (IMP)VKST_BgYesWhenEnabled);
}

static void VKST_BgHookBool0Class(Class cls, NSString *selName) {
    if (!cls) return;
    SEL sel = NSSelectorFromString(selName);
    IMP orig = NULL;
    if (VKSTHookClassMethod(cls, sel, (IMP)VKST_BgYesClassWhenEnabled, &orig) && orig && orig != (IMP)VKST_BgYesClassWhenEnabled) {
        gBgNoParamBoolMut[VKSTMapKey(object_getClass(cls), sel)] = [NSValue valueWithPointer:(const void *)orig];
    }
}

static void VKST_BgHookSetBool(Class cls, NSString *selName) {
    if (!cls) return;
    VKSTHookIntoMap(gBgSetBoolMut, cls, NSSelectorFromString(selName), (IMP)VKST_BgSetBoolYesWhenEnabled);
}

static void VKST_BgHookVoid0(Class cls, NSString *selName) {
    if (!cls) return;
    VKSTHookIntoMap(gBgVoid0Mut, cls, NSSelectorFromString(selName), (IMP)VKST_BgVoid0WhenEnabled);
}

static void VKST_BgHookVoid1Obj(Class cls, NSString *selName) {
    if (!cls) return;
    VKSTHookIntoMap(gBgVoid1ObjMut, cls, NSSelectorFromString(selName), (IMP)VKST_BgVoid1ObjWhenEnabled);
}

static void VKSTInstallBgPlaybackHooks(void) {
    gTrackedAVPlayers = [NSHashTable weakObjectsHashTable];
    gTrackedAVPlayerLayers = [NSHashTable weakObjectsHashTable];
    gTrackedPiPControllers = [NSHashTable weakObjectsHashTable];
    gSnapshotBgPlayers = [NSHashTable weakObjectsHashTable];
    gBgNoParamBoolMut = [NSMutableDictionary dictionary];
    gBgSetBoolMut = [NSMutableDictionary dictionary];
    gBgVoid0Mut = [NSMutableDictionary dictionary];
    gBgVoid1ObjMut = [NSMutableDictionary dictionary];

    Class asCls = [AVAudioSession class];
    Method mSC1 = class_getInstanceMethod(asCls, @selector(setCategory:error:));
    if (mSC1) {
        gOrigAudioSessionSetCatErr = (BOOL (*)(id, SEL, AVAudioSessionCategory, NSError * __autoreleasing *))method_getImplementation(mSC1);
        method_setImplementation(mSC1, (IMP)VKST_AudioSessionSetCatErr);
    }
    Method mSC2 = class_getInstanceMethod(asCls, @selector(setCategory:options:error:));
    if (mSC2) {
        gOrigAudioSessionSetCatOptErr = (BOOL (*)(id, SEL, AVAudioSessionCategory, AVAudioSessionCategoryOptions, NSError * __autoreleasing *))method_getImplementation(mSC2);
        method_setImplementation(mSC2, (IMP)VKST_AudioSessionSetCatOptErr);
    }
    Method mSC3 = class_getInstanceMethod(asCls, @selector(setCategory:mode:options:error:));
    if (mSC3) {
        gOrigAudioSessionSetCatModeOptErr = (BOOL (*)(id, SEL, AVAudioSessionCategory, AVAudioSessionMode, AVAudioSessionCategoryOptions, NSError * __autoreleasing *))method_getImplementation(mSC3);
        method_setImplementation(mSC3, (IMP)VKST_AudioSessionSetCatModeOptErr);
    }
    Method mSA1 = class_getInstanceMethod(asCls, @selector(setActive:error:));
    if (mSA1) {
        gOrigAudioSessionSetActiveErr = (BOOL (*)(id, SEL, BOOL, NSError * __autoreleasing *))method_getImplementation(mSA1);
        method_setImplementation(mSA1, (IMP)VKST_AudioSessionSetActiveErr);
    }
    Method mSA2 = class_getInstanceMethod(asCls, @selector(setActive:withOptions:error:));
    if (mSA2) {
        gOrigAudioSessionSetActiveOptErr = (BOOL (*)(id, SEL, BOOL, AVAudioSessionSetActiveOptions, NSError * __autoreleasing *))method_getImplementation(mSA2);
        method_setImplementation(mSA2, (IMP)VKST_AudioSessionSetActiveOptErr);
    }

    Class avpCls = [AVPlayer class];
    Method mPPlay = class_getInstanceMethod(avpCls, @selector(play));
    if (mPPlay) {
        gOrigAVPlayerPlay = (void (*)(id, SEL))method_getImplementation(mPPlay);
        method_setImplementation(mPPlay, (IMP)VKST_AVPlayerPlay);
    }
    Method mPPause = class_getInstanceMethod(avpCls, @selector(pause));
    if (mPPause) {
        gOrigAVPlayerPause = (void (*)(id, SEL))method_getImplementation(mPPause);
        method_setImplementation(mPPause, (IMP)VKST_AVPlayerPause);
    }
    Method mPRate = class_getInstanceMethod(avpCls, @selector(setRate:));
    if (mPRate) {
        gOrigAVPlayerSetRate = (void (*)(id, SEL, float))method_getImplementation(mPRate);
        method_setImplementation(mPRate, (IMP)VKST_AVPlayerSetRate);
    }
    Method mPPlayRate = class_getInstanceMethod(avpCls, @selector(playImmediatelyAtRate:));
    if (mPPlayRate) {
        gOrigAVPlayerPlayImmediatelyAtRate = (void (*)(id, SEL, float))method_getImplementation(mPPlayRate);
        method_setImplementation(mPPlayRate, (IMP)VKST_AVPlayerPlayImmediatelyAtRate);
    }
    Method mLSet = class_getInstanceMethod([AVPlayerLayer class], @selector(setPlayer:));
    if (mLSet) {
        gOrigAVPlayerLayerSetPlayer = (void (*)(id, SEL, AVPlayer *))method_getImplementation(mLSet);
        method_setImplementation(mLSet, (IMP)VKST_AVPlayerLayerSetPlayer);
    }
    Class pipCls = NSClassFromString(@"AVPictureInPictureController");
    if (pipCls) {
        Method mPip1 = class_getInstanceMethod(pipCls, NSSelectorFromString(@"initWithPlayerLayer:"));
        if (mPip1) {
            gOrigPiPInitWithLayer = (id (*)(id, SEL, id))method_getImplementation(mPip1);
            method_setImplementation(mPip1, (IMP)VKST_PiPInitWithLayer);
        }
        Method mPip2 = class_getInstanceMethod(pipCls, NSSelectorFromString(@"initWithContentSource:"));
        if (mPip2) {
            gOrigPiPInitWithContent = (id (*)(id, SEL, id))method_getImplementation(mPip2);
            method_setImplementation(mPip2, (IMP)VKST_PiPInitWithContent);
        }
    }

    Class bgMgrCls = NSClassFromString(@"VKAudioBackgroundStreamingManager");
    if (bgMgrCls) {
        VKST_BgHookVoid1Obj(bgMgrCls, @"applicationDidEnterBackgroundNotification:");
        VKST_BgHookVoid1Obj(bgMgrCls, @"applicationWillResignActiveNotification:");
        VKST_BgHookVoid0(bgMgrCls, @"pause");
        Method mCnt = class_getInstanceMethod(bgMgrCls, NSSelectorFromString(@"backgroundsCount"));
        if (mCnt) {
            gOrigBgStreamingCount = (NSInteger (*)(id, SEL))method_getImplementation(mCnt);
            method_setImplementation(mCnt, (IMP)VKST_BgStreamingCount);
        }
        Method mSecs = class_getInstanceMethod(bgMgrCls, NSSelectorFromString(@"audioPlayer:updatedListenedSeconds:"));
        if (mSecs) {
            gOrigBgAudioUpdatedSecs = (void (*)(id, SEL, id, double))method_getImplementation(mSecs);
            method_setImplementation(mSecs, (IMP)VKST_BgAudioUpdatedSecs);
        }
        Method mTime = class_getInstanceMethod(bgMgrCls, NSSelectorFromString(@"queuePlayerController:didPlayToTime:"));
        if (mTime) {
            gOrigBgQueueDidPlayTime = (void (*)(id, SEL, id, double))method_getImplementation(mTime);
            method_setImplementation(mTime, (IMP)VKST_BgQueueDidPlayTime);
        }
    }

    VKST_BgHookVoid0(NSClassFromString(@"ACRAudioBackgroundStreamingRestrictions"), @"pauseIfNeeded");

    Class apProxyCls = NSClassFromString(@"AudioPlayerProxyDefault");
    if (apProxyCls) {
        VKST_BgHookBool0Instance(apProxyCls, @"canListenBackground");
        VKST_BgHookBool0Instance(apProxyCls, @"canListenPodcastsInBackground");
        VKST_BgHookVoid0(apProxyCls, @"pauseInBackground");
        VKST_BgHookVoid0(apProxyCls, @"pauseRestriction");
    }

    Class pipPolicyCls = NSClassFromString(@"VideoPiPPolicy");
    if (pipPolicyCls) {
        VKST_BgHookBool0Class(pipPolicyCls, @"pictureInPictureEnabled");
        VKST_BgHookBool0Class(pipPolicyCls, @"pictureInPictureLivesEnabled");
        VKST_BgHookBool0Class(pipPolicyCls, @"nativePictureInPictureEnabled");
    }

    Class owlkEnvCls = NSClassFromString(@"OWLKEnvironment");
    if (owlkEnvCls) {
        VKST_BgHookBool0Instance(owlkEnvCls, @"allowsBackgroundPlayback");
        VKST_BgHookSetBool(owlkEnvCls, @"setAllowsBackgroundPlayback:");
        VKST_BgHookBool0Instance(owlkEnvCls, @"useSystemPictureInPicture");
        VKST_BgHookSetBool(owlkEnvCls, @"setUseSystemPictureInPicture:");
    }

    Class vidMgrCls = NSClassFromString(@"VideoModernPlayerManager");
    if (vidMgrCls) {
        VKST_BgHookBool0Instance(vidMgrCls, @"isBackgroundPlaybackAvailable");
        VKST_BgHookSetBool(vidMgrCls, @"setBackgroundPlaybackAvailable:");
        VKST_BgHookBool0Instance(vidMgrCls, @"isForceEnabledBgPlay");
        VKST_BgHookBool0Instance(vidMgrCls, @"enabledForceBgPlay");
        VKST_BgHookSetBool(vidMgrCls, @"setEnabledForceBgPlay:");
        VKSTHookIntoMap(gBgVoid0Mut, vidMgrCls, NSSelectorFromString(@"pausePlayback"), (IMP)VKST_BgTransitionVoid0);
        VKSTHookIntoMap(gBgVoid1ObjMut, vidMgrCls, NSSelectorFromString(@"pausePlayerView:"), (IMP)VKST_BgTransitionVoid1Obj);
        VKSTHookIntoMap(gBgVoid0Mut, vidMgrCls, NSSelectorFromString(@"stopAllPlayers"), (IMP)VKST_BgTransitionVoid0);
        VKSTHookIntoMap(gBgVoid1ObjMut, vidMgrCls, NSSelectorFromString(@"stopPlayerView:"), (IMP)VKST_BgTransitionVoid1Obj);
        VKSTHookIntoMap(gBgVoid0Mut, vidMgrCls, NSSelectorFromString(@"deactivateCommandCenter"), (IMP)VKST_BgCommandVoid0);
    }

    Class owlkViewCls = NSClassFromString(@"OWLKPlayerView");
    if (owlkViewCls) {
        VKST_BgHookBool0Instance(owlkViewCls, @"pipEnabled");
        VKST_BgHookSetBool(owlkViewCls, @"setPipEnabled:");
        VKSTHookIntoMap(gBgVoid0Mut, owlkViewCls, NSSelectorFromString(@"stop"), (IMP)VKST_BgTransitionVoid0);
        VKSTHookIntoMap(gBgSetBoolMut, owlkViewCls, NSSelectorFromString(@"setPaused:"), (IMP)VKST_BgTransitionSetPaused);
    }

    Class owlkMgrCls = NSClassFromString(@"OWLKPlayerManager");
    if (owlkMgrCls) {
        VKSTHookIntoMap(gBgVoid0Mut, owlkMgrCls, NSSelectorFromString(@"deactivateCommandCenter"), (IMP)VKST_BgCommandVoid0);
        VKSTHookIntoMap(gBgSetBoolMut, owlkMgrCls, NSSelectorFromString(@"setPlaybackActive:"), (IMP)VKST_BgCommandSetPlaybackActive);
    }

    VKST_BgHookBool0Instance(NSClassFromString(@"OWLKVideo"), @"canPlayInBackground");
    VKST_BgHookBool0Instance(NSClassFromString(@"ggqRGOK5KxpPV6boc1nQQCDnq73SrsgR"), @"canPlayInBackground");
    VKST_BgHookBool0Instance(NSClassFromString(@"_TtC15TFGarnetBoulder17ClipVideoTypeImpl"), @"canPlayInBackground");
    VKST_BgHookBool0Instance(NSClassFromString(@"_TtC15UZMapleSolstice12CMCClipModel"), @"cmcCanPlayInBackground");

    Class bgPromoCls = NSClassFromString(@"_TtC8GMForest25VKVideoBgPlayPromoService");
    if (bgPromoCls) {
        VKST_BgHookVoid0(bgPromoCls, @"applicationWillResignActive");
        VKST_BgHookVoid0(bgPromoCls, @"applicationDidEnterBackground");
        VKST_BgHookVoid0(bgPromoCls, @"showBgPlayPromoPopupFromSettings");
    }

    gBgNoParamBoolMap = [gBgNoParamBoolMut copy];
    gBgSetBoolMap = [gBgSetBoolMut copy];
    gBgVoid0Map = [gBgVoid0Mut copy];
    gBgVoid1ObjMap = [gBgVoid1ObjMut copy];
    gBgNoParamBoolMut = nil;
    gBgSetBoolMut = nil;
    gBgVoid0Mut = nil;
    gBgVoid1ObjMut = nil;

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        VKSTHandleBgLifecycleWillResign();
    }];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        gLastBackgroundEnterTime = CFAbsoluteTimeGetCurrent();
        VKSTHandleBgLifecycleDidEnterBg();
        VKSTLog(@"APP", @"didEnterBackground");
        [VKSTLogger refreshConnectionState:@"didEnterBackground"];
    }];
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        VKSTRestoreForegroundLayers(NO);
        VKSTRecoverNetworkAfterBackground();
        VKSTLog(@"APP", @"willEnterForeground");
        [VKSTLogger refreshConnectionState:@"willEnterForeground"];
    }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        VKSTRestoreForegroundLayers(YES);
        VKSTLog(@"APP", @"didBecomeActive");
        [VKSTLogger refreshConnectionState:@"didBecomeActive"];
    }];
}

__attribute__((constructor))
static void VKStealthTweakInit(void) {
    @autoreleasepool {
        VKSTCleanupStaleTempFiles();
        gServiceLocators = [NSHashTable weakObjectsHashTable];
        gFeedCaches = [NSHashTable weakObjectsHashTable];
        gShowcaseColViews = [NSHashTable weakObjectsHashTable];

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
        Method mDataURL = class_getInstanceMethod(sessionCls, @selector(dataTaskWithURL:));
        if (mDataURL) {
            gOrigDataTaskWithURL = (NSURLSessionDataTask *(*)(id, SEL, NSURL *))method_getImplementation(mDataURL);
            method_setImplementation(mDataURL, (IMP)VKST_dataTaskWithURL);
        }
        Method mDataURLComp = class_getInstanceMethod(sessionCls, @selector(dataTaskWithURL:completionHandler:));
        if (mDataURLComp) {
            gOrigDataTaskWithURLCompletion = (NSURLSessionDataTask *(*)(id, SEL, NSURL *, void (^)(NSData *, NSURLResponse *, NSError *)))method_getImplementation(mDataURLComp);
            method_setImplementation(mDataURLComp, (IMP)VKST_dataTaskWithURLCompletion);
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
        Method mUpFile = class_getInstanceMethod(sessionCls, @selector(uploadTaskWithRequest:fromFile:));
        if (mUpFile) {
            gOrigUploadTaskWithReqFile = (NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSURL *))method_getImplementation(mUpFile);
            method_setImplementation(mUpFile, (IMP)VKST_uploadTaskWithRequestFromFile);
        }
        Method mUpFileComp = class_getInstanceMethod(sessionCls, @selector(uploadTaskWithRequest:fromFile:completionHandler:));
        if (mUpFileComp) {
            gOrigUploadTaskWithReqFileCompletion = (NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSURL *, void (^)(NSData *, NSURLResponse *, NSError *)))method_getImplementation(mUpFileComp);
            method_setImplementation(mUpFileComp, (IMP)VKST_uploadTaskWithRequestFromFileCompletion);
        }

        Class vkmMainCls = NSClassFromString(@"VKMMainController");
        if (vkmMainCls) {
            Method mItemsAnim = class_getInstanceMethod(vkmMainCls, NSSelectorFromString(@"setItems:animated:"));
            if (mItemsAnim) {
                gOrigMainSetItemsAnimated = (void (*)(id, SEL, NSArray *, BOOL))method_getImplementation(mItemsAnim);
                method_setImplementation(mItemsAnim, (IMP)VKST_MainSetItemsAnimated);
            }
            Method mItems = class_getInstanceMethod(vkmMainCls, NSSelectorFromString(@"setItems:"));
            if (mItems) {
                gOrigMainSetItems = (void (*)(id, SEL, NSArray *))method_getImplementation(mItems);
                method_setImplementation(mItems, (IMP)VKST_MainSetItems);
            }
            for (NSString *s in @[
                @"tabBarController:contextMenuForItemAt:viewController:",
                @"tabBarController:menuForItemAt:viewController:"
            ]) {
                Method m = class_getInstanceMethod(vkmMainCls, NSSelectorFromString(s));
                if (m) method_setImplementation(m, (IMP)VKST_ReturnNilTabItemVC);
            }
            Method mShouldAdd = class_getInstanceMethod(vkmMainCls, NSSelectorFromString(@"tabBarController:shouldAddContextMenuInteractionForItemAtIndex:"));
            if (mShouldAdd) method_setImplementation(mShouldAdd, (IMP)VKST_ReturnNoTabIdx);
            Method mCtxVC = class_getInstanceMethod(vkmMainCls, NSSelectorFromString(@"tabBarController:contextMenuForViewController:withInteraction:"));
            if (mCtxVC) method_setImplementation(mCtxVC, (IMP)VKST_ReturnNil3Obj);
            for (NSString *s in @[@"tabBarController:didLongPress:", @"tabBarController:didLongSelectViewController:"]) {
                Method m = class_getInstanceMethod(vkmMainCls, NSSelectorFromString(s));
                if (m) method_setImplementation(m, (IMP)VKST_MainDidLongPress);
            }
        }

        for (NSString *tbName in @[@"DSUITabBarView", @"VATabbar", @"UITabBar"]) {
            Class tbCls = NSClassFromString(tbName);
            if (!tbCls) continue;
            SEL sLay = @selector(layoutSubviews);
            if (VKSTClassHasOwnMethod(tbCls, sLay)) {
                IMP origLay = method_getImplementation(class_getInstanceMethod(tbCls, sLay));
                IMP replLay = imp_implementationWithBlock(^(UIView *self) {
                    if (origLay) ((void (*)(id, SEL))origLay)(self, sLay);
                    if (VKSTLiquidGlassDockEnabled() && self.bounds.size.width > 120 && self.bounds.size.height > 30 && self.bounds.size.height < 130) {
                        VKSTApplyLiquidGlassToTabBar(self);
                    }
                });
                VKSTHookInstanceMethod(tbCls, sLay, replLay, NULL);
            }
        }

        Class dsuiBarViewCls = NSClassFromString(@"DSUITabBarView");
        if (dsuiBarViewCls) {
            Method mCtx = class_getInstanceMethod(dsuiBarViewCls, NSSelectorFromString(@"contextMenuInteraction:configurationForMenuAtLocation:"));
            if (mCtx) method_setImplementation(mCtx, (IMP)VKST_ReturnNilContextMenu);
        }

        Class dsuiItemViewCls = NSClassFromString(@"_TtCO10JREEFalcon4DSUI14TabBarItemView");
        if (dsuiItemViewCls) {
            Method mLP = class_getInstanceMethod(dsuiItemViewCls, NSSelectorFromString(@"handleLongPress:"));
            if (mLP) {
                gOrigDSUIItemHandleLongPress = (void (*)(id, SEL, id))method_getImplementation(mLP);
                method_setImplementation(mLP, (IMP)VKST_DSUIItemHandleLongPress);
            }
            Method mCtx = class_getInstanceMethod(dsuiItemViewCls, NSSelectorFromString(@"contextMenuInteraction:configurationForMenuAtLocation:"));
            if (mCtx) method_setImplementation(mCtx, (IMP)VKST_ReturnNilContextMenu);
        }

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
            Method mMax = class_getInstanceMethod(vaTabCls, NSSelectorFromString(@"_effectiveMaxItems"));
            if (mMax) {
                gOrigVAMaxItems = (NSUInteger (*)(id, SEL))method_getImplementation(mMax);
                method_setImplementation(mMax, (IMP)VKST_VAMaxItems);
            }
            Method mShouldAdd = class_getInstanceMethod(vaTabCls, NSSelectorFromString(@"tabbar:shouldAddContextMenuInteractionForItemAtIndex:"));
            if (mShouldAdd) method_setImplementation(mShouldAdd, (IMP)VKST_ReturnNoTabIdx);
            Method mCtx = class_getInstanceMethod(vaTabCls, NSSelectorFromString(@"tabbar:contextMenuForItemAtIndex:withInteraction:"));
            if (mCtx) method_setImplementation(mCtx, (IMP)VKST_ReturnNilTabUIntObj);
            Method mLong = class_getInstanceMethod(vaTabCls, NSSelectorFromString(@"tabbar:didLongSelectItemAtIndex:"));
            if (mLong) method_setImplementation(mLong, (IMP)VKST_VA_didLongSelect);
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

        Method mSwipeCfg = class_getClassMethod([UISwipeActionsConfiguration class], @selector(configurationWithActions:));
        if (mSwipeCfg) {
            IMP origSwipe = method_getImplementation(mSwipeCfg);
            IMP replSwipe = imp_implementationWithBlock(^UISwipeActionsConfiguration *(id self, NSArray<UIContextualAction *> *actions) {
                if (!VKSTAntiReadEnabled() || actions.count == 0) {
                    return ((UISwipeActionsConfiguration *(*)(id, SEL, NSArray *))origSwipe)(self, @selector(configurationWithActions:), actions);
                }
                BOOL looksLikeChatSwipe = NO;
                BOOL hasReadAction = NO;
                NSMutableArray<UIContextualAction *> *mutActions = [NSMutableArray arrayWithCapacity:actions.count + 1];
                for (UIContextualAction *act in actions) {
                    NSString *tl = [act.title ?: @"" lowercaseString];
                    if ([tl containsString:@"звук"] || [tl containsString:@"удалить"] || [tl containsString:@"архив"] ||
                        [tl containsString:@"закреп"] || [tl containsString:@"прочит"] ||
                        [tl containsString:@"mute"] || [tl containsString:@"delete"] ||
                        [tl containsString:@"archive"] || [tl isEqualToString:@"read"] || [tl isEqualToString:@"unread"]) {
                        looksLikeChatSwipe = YES;
                    }
                    BOOL isReadBtn = (([tl containsString:@"прочит"] && ![tl containsString:@"не прочит"] && ![tl containsString:@"непрочит"]) ||
                                      [tl isEqualToString:@"read"] || [tl isEqualToString:@"mark as read"]);
                    if (isReadBtn) {
                        hasReadAction = YES;
                        UIContextualActionHandler origHandler = [act.handler copy];
                        UIContextualAction *wrapped = [UIContextualAction contextualActionWithStyle:act.style title:act.title handler:^(UIContextualAction *a, UIView *srcView, void (^completion)(BOOL)) {
                            VKSTSetAllowReadWindow(6.0);
                            if (origHandler) origHandler(a, srcView, completion);
                            else if (completion) completion(YES);
                        }];
                        wrapped.image = act.image;
                        wrapped.backgroundColor = act.backgroundColor;
                        [mutActions addObject:wrapped];
                    } else {
                        [mutActions addObject:act];
                    }
                }
                if (looksLikeChatSwipe && !hasReadAction) {
                    UIContextualAction *readAct = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Прочитать" handler:^(UIContextualAction *a, UIView *srcView, void (^completion)(BOOL)) {
                        VKSTSetAllowReadWindow(6.0);
                        UITableViewCell *foundCell = nil;
                        UITableView *foundTable = nil;
                        UIView *cur = srcView;
                        while (cur) {
                            if (!foundCell && [cur isKindOfClass:[UITableViewCell class]]) foundCell = (UITableViewCell *)cur;
                            if (!foundTable && [cur isKindOfClass:[UITableView class]]) foundTable = (UITableView *)cur;
                            cur = cur.superview;
                        }
                        if (!foundCell && foundTable) {
                            for (UITableViewCell *c in foundTable.visibleCells) {
                                if (c.frame.origin.x < -5.0 || c.showingDeleteConfirmation) { foundCell = c; break; }
                            }
                        }
                        if (!foundCell) {
                            UIWindow *kw = VKSTFindKeyWindow();
                            NSMutableArray<UIView *> *q = kw ? [NSMutableArray arrayWithObject:kw] : [NSMutableArray array];
                            while (q.count > 0) {
                                UIView *v = q.firstObject;
                                [q removeObjectAtIndex:0];
                                if ([v isKindOfClass:[UITableView class]]) {
                                    UITableView *tv = (UITableView *)v;
                                    for (UITableViewCell *c in tv.visibleCells) {
                                        if (c.frame.origin.x < -5.0 || c.showingDeleteConfirmation) { foundCell = c; foundTable = tv; break; }
                                    }
                                    if (foundCell) break;
                                }
                                [q addObjectsFromArray:v.subviews];
                            }
                        }
                        long long peerId = 0;
                        NSArray *keys = @[@"peerId", @"peer_id", @"dialogId", @"dialog_id", @"chatId", @"conversationId"];
                        NSArray *holders = @[@"viewModel", @"model", @"dialog", @"conversation", @"item"];
                        NSMutableArray *objs = [NSMutableArray array];
                        if (foundCell) [objs addObject:foundCell];
                        for (NSString *hk in holders) {
                            SEL hs = NSSelectorFromString(hk);
                            if (foundCell && [foundCell respondsToSelector:hs]) {
                                id subObj = ((id (*)(id, SEL))objc_msgSend)(foundCell, hs);
                                if (subObj) [objs addObject:subObj];
                            }
                        }
                        for (id obj in objs) {
                            for (NSString *pk in keys) {
                                SEL ps = NSSelectorFromString(pk);
                                if ([obj respondsToSelector:ps]) {
                                    NSMethodSignature *sig = [obj methodSignatureForSelector:ps];
                                    if (sig && sig.methodReturnLength > 0 && sig.methodReturnType[0] != '@' && sig.methodReturnType[0] != '#') {
                                        long long val = ((long long (*)(id, SEL))objc_msgSend)(obj, ps);
                                        if (val != 0) { peerId = val; break; }
                                    }
                                }
                            }
                            if (peerId != 0) break;
                        }
                        if (peerId != 0) {
                            NSDictionary<NSString *, NSString *> *sess = VKSTCopyVKAPISessionParams();
                            NSString *token = sess[@"token"];
                            NSString *authHdr = sess[@"auth"];
                            if (token.length > 0 || authHdr.length > 0) {
                                NSString *host = sess[@"host"].length > 0 ? sess[@"host"] : @"api.vk.ru";
                                NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/method/messages.markAsRead", host]];
                                if (u) {
                                    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
                                    req.HTTPMethod = @"POST";
                                    [NSURLProtocol setProperty:@YES forKey:@"vkst_internal_music" inRequest:req];
                                    [req setValue:@"application/x-www-form-urlencoded; charset=UTF-8" forHTTPHeaderField:@"Content-Type"];
                                    if (sess[@"ua"].length > 0) [req setValue:sess[@"ua"] forHTTPHeaderField:@"User-Agent"];
                                    if (authHdr.length > 0 && token.length == 0) [req setValue:authHdr forHTTPHeaderField:@"Authorization"];
                                    NSString *ver = sess[@"v"].length > 0 ? sess[@"v"] : @"5.199";
                                    NSString *body = [NSString stringWithFormat:@"peer_id=%lld&mark_conversation_as_read=1&v=%@", peerId, ver];
                                    if (token.length > 0) body = [body stringByAppendingFormat:@"&access_token=%@", token];
                                    req.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
                                    [[[NSURLSession sharedSession] dataTaskWithRequest:req] resume];
                                }
                            }
                        } else if (foundTable && foundCell) {
                            NSIndexPath *ip = [foundTable indexPathForCell:foundCell];
                            if (ip && [foundTable.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
                                dispatch_async(dispatch_get_main_queue(), ^{
                                    [foundTable.delegate tableView:foundTable didSelectRowAtIndexPath:ip];
                                });
                            }
                        }
                        UIImpactFeedbackGenerator *hf = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
                        [hf impactOccurred];
                        if (completion) completion(YES);
                    }];
                    readAct.backgroundColor = [UIColor systemBlueColor];
                    readAct.image = [UIImage systemImageNamed:@"checkmark.message.fill"];
                    [mutActions addObject:readAct];
                }
                return ((UISwipeActionsConfiguration *(*)(id, SEL, NSArray *))origSwipe)(self, @selector(configurationWithActions:), looksLikeChatSwipe ? mutActions : actions);
            });
            method_setImplementation(mSwipeCfg, replSwipe);
        }

        Method mAppear = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
        if (mAppear) {
            gOrigVCViewDidAppear = (void (*)(id, SEL, BOOL))method_getImplementation(mAppear);
            method_setImplementation(mAppear, (IMP)VKST_vcViewDidAppear);
        }
        Method mLayout = class_getInstanceMethod([UIViewController class], @selector(viewDidLayoutSubviews));
        if (mLayout) {
            gOrigVCViewDidLayoutSubviews = (void (*)(id, SEL))method_getImplementation(mLayout);
            method_setImplementation(mLayout, (IMP)VKST_vcViewDidLayoutSubviews);
        }
        if (VKSTUnifiedMusicTabEnabled()) {
            for (NSString *cn in @[@"VKMNavigationController", @"VANavigationController", @"UINavigationController"]) {
                Class nc = NSClassFromString(cn);
                if (!nc) continue;
                SEL sPush1 = NSSelectorFromString(@"pushViewController:");
                if (VKSTClassHasOwnMethod(nc, sPush1)) {
                    IMP orig = method_getImplementation(class_getInstanceMethod(nc, sPush1));
                    IMP repl = imp_implementationWithBlock(^(id self, UIViewController *vc) {
                        if (orig) ((void (*)(id, SEL, UIViewController *))orig)(self, sPush1, vc);
                        VKSTScheduleUnifiedMusicBackUpdate();
                    });
                    VKSTHookInstanceMethod(nc, sPush1, repl, NULL);
                }
                SEL sPush2 = @selector(pushViewController:animated:);
                if (VKSTClassHasOwnMethod(nc, sPush2)) {
                    IMP orig = method_getImplementation(class_getInstanceMethod(nc, sPush2));
                    IMP repl = imp_implementationWithBlock(^(id self, UIViewController *vc, BOOL animated) {
                        if (orig) ((void (*)(id, SEL, UIViewController *, BOOL))orig)(self, sPush2, vc, animated);
                        VKSTScheduleUnifiedMusicBackUpdate();
                    });
                    VKSTHookInstanceMethod(nc, sPush2, repl, NULL);
                }
                SEL sPush3 = NSSelectorFromString(@"pushViewController:animated:completion:");
                if (VKSTClassHasOwnMethod(nc, sPush3)) {
                    IMP orig = method_getImplementation(class_getInstanceMethod(nc, sPush3));
                    IMP repl = imp_implementationWithBlock(^(id self, UIViewController *vc, BOOL animated, id completion) {
                        if (orig) ((void (*)(id, SEL, UIViewController *, BOOL, id))orig)(self, sPush3, vc, animated, completion);
                        VKSTScheduleUnifiedMusicBackUpdate();
                    });
                    VKSTHookInstanceMethod(nc, sPush3, repl, NULL);
                }
                SEL sSet1 = NSSelectorFromString(@"setViewControllers:");
                if (VKSTClassHasOwnMethod(nc, sSet1)) {
                    IMP orig = method_getImplementation(class_getInstanceMethod(nc, sSet1));
                    IMP repl = imp_implementationWithBlock(^(id self, NSArray<UIViewController *> *vcs) {
                        if (orig) ((void (*)(id, SEL, NSArray<UIViewController *> *))orig)(self, sSet1, vcs);
                        VKSTScheduleUnifiedMusicBackUpdate();
                    });
                    VKSTHookInstanceMethod(nc, sSet1, repl, NULL);
                }
                SEL sSet2 = @selector(setViewControllers:animated:);
                if (VKSTClassHasOwnMethod(nc, sSet2)) {
                    IMP orig = method_getImplementation(class_getInstanceMethod(nc, sSet2));
                    IMP repl = imp_implementationWithBlock(^(id self, NSArray<UIViewController *> *vcs, BOOL animated) {
                        if (orig) ((void (*)(id, SEL, NSArray<UIViewController *> *, BOOL))orig)(self, sSet2, vcs, animated);
                        VKSTScheduleUnifiedMusicBackUpdate();
                    });
                    VKSTHookInstanceMethod(nc, sSet2, repl, NULL);
                }
                for (NSValue *selVal in @[[NSValue valueWithPointer:@selector(popViewControllerAnimated:)], [NSValue valueWithPointer:@selector(popToRootViewControllerAnimated:)]]) {
                    SEL s = (SEL)[selVal pointerValue];
                    if (VKSTClassHasOwnMethod(nc, s)) {
                        Method m = class_getInstanceMethod(nc, s);
                        const char *enc = method_getTypeEncoding(m);
                        IMP orig = method_getImplementation(m);
                        IMP repl = (enc && enc[0] == 'v')
                            ? imp_implementationWithBlock(^(id self, BOOL animated) {
                                if (orig) ((void (*)(id, SEL, BOOL))orig)(self, s, animated);
                                VKSTScheduleUnifiedMusicBackUpdate();
                            })
                            : imp_implementationWithBlock(^id(id self, BOOL animated) {
                                id res = orig ? ((id (*)(id, SEL, BOOL))orig)(self, s, animated) : nil;
                                VKSTScheduleUnifiedMusicBackUpdate();
                                return res;
                            });
                        VKSTHookInstanceMethod(nc, s, repl, NULL);
                    }
                }
                SEL sPopTo = @selector(popToViewController:animated:);
                if (VKSTClassHasOwnMethod(nc, sPopTo)) {
                    Method m = class_getInstanceMethod(nc, sPopTo);
                    const char *enc = method_getTypeEncoding(m);
                    IMP orig = method_getImplementation(m);
                    IMP repl = (enc && enc[0] == 'v')
                        ? imp_implementationWithBlock(^(id self, UIViewController *vc, BOOL animated) {
                            if (orig) ((void (*)(id, SEL, UIViewController *, BOOL))orig)(self, sPopTo, vc, animated);
                            VKSTScheduleUnifiedMusicBackUpdate();
                        })
                        : imp_implementationWithBlock(^id(id self, UIViewController *vc, BOOL animated) {
                            id res = orig ? ((id (*)(id, SEL, UIViewController *, BOOL))orig)(self, sPopTo, vc, animated) : nil;
                            VKSTScheduleUnifiedMusicBackUpdate();
                            return res;
                        });
                    VKSTHookInstanceMethod(nc, sPopTo, repl, NULL);
                }
            }
        }
        Method mColLayout = class_getInstanceMethod([UICollectionView class], @selector(layoutSubviews));
        if (mColLayout) {
            gOrigColViewLayoutSubviews = (void (*)(id, SEL))method_getImplementation(mColLayout);
            method_setImplementation(mColLayout, (IMP)VKST_colViewLayoutSubviews);
        }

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


        Class kitClient = NSClassFromString(@"KITHTTPClient");
        if (kitClient) {
            Method mComp = class_getInstanceMethod(kitClient, NSSelectorFromString(@"httpRequestCompleted:urlRequest:urlResponse:data:error:startTime:metrics:"));
            if (mComp) {
                gOrigKITClientCompleted = (void (*)(id, SEL, id, NSURLRequest *, NSURLResponse *, NSData *, NSError *, double, id))method_getImplementation(mComp);
                method_setImplementation(mComp, (IMP)VKST_KITClientCompleted);
            }
        }

        Class kitResp = NSClassFromString(@"KITHTTPResponse");
        if (kitResp) {
            Method mInit = class_getInstanceMethod(kitResp, NSSelectorFromString(@"initWithData:request:urlResponse:error:"));
            if (mInit) {
                gOrigKITRespInit = (id (*)(id, SEL, NSData *, NSURLRequest *, NSURLResponse *, NSError *))method_getImplementation(mInit);
                method_setImplementation(mInit, (IMP)VKST_KITRespInit);
            }
            Method mData0 = class_getInstanceMethod(kitResp, NSSelectorFromString(@"toData"));
            if (mData0) {
                gOrigKITRespToData = (id (*)(id, SEL))method_getImplementation(mData0);
                method_setImplementation(mData0, (IMP)VKST_KITRespToData);
            }
            Method mDataE = class_getInstanceMethod(kitResp, NSSelectorFromString(@"toDataWithError:"));
            if (mDataE) {
                gOrigKITRespToDataWithErr = (id (*)(id, SEL, NSError * __autoreleasing *))method_getImplementation(mDataE);
                method_setImplementation(mDataE, (IMP)VKST_KITRespToDataWithErr);
            }
            Method m1 = class_getInstanceMethod(kitResp, NSSelectorFromString(@"toJSONObjectWithError:"));
            if (m1) {
                gOrigKITRespToJSONObj = (id (*)(id, SEL, NSError * __autoreleasing *))method_getImplementation(m1);
                method_setImplementation(m1, (IMP)VKST_KITRespToJSONObj);
            }
            Method m2 = class_getInstanceMethod(kitResp, NSSelectorFromString(@"toJSONDictionaryWithError:"));
            if (m2) {
                gOrigKITRespToJSONDict = (id (*)(id, SEL, NSError * __autoreleasing *))method_getImplementation(m2);
                method_setImplementation(m2, (IMP)VKST_KITRespToJSONDict);
            }
            Method m3 = class_getInstanceMethod(kitResp, NSSelectorFromString(@"toJSONDictionaryOrArrayWithError:"));
            if (m3) {
                gOrigKITRespToJSONDictOrArr = (id (*)(id, SEL, NSError * __autoreleasing *))method_getImplementation(m3);
                method_setImplementation(m3, (IMP)VKST_KITRespToJSONDictOrArr);
            }
            Method m4 = class_getInstanceMethod(kitResp, NSSelectorFromString(@"toJSONArrayWithError:"));
            if (m4) {
                gOrigKITRespToJSONArr = (id (*)(id, SEL, NSError * __autoreleasing *))method_getImplementation(m4);
                method_setImplementation(m4, (IMP)VKST_KITRespToJSONArr);
            }
        }

        Class mpCls = NSClassFromString(@"MessagePack");
        if (mpCls) {
            Method m = class_getClassMethod(mpCls, NSSelectorFromString(@"unpackData:onlyStringKeys:skipEmptyLines:error:"));
            if (m) {
                gOrigMsgPackUnpack = (id (*)(id, SEL, NSData *, BOOL, BOOL, NSError * __autoreleasing *))method_getImplementation(m);
                method_setImplementation(m, (IMP)VKST_MsgPackUnpack);
            }
        }

        Class mpSerCls = NSClassFromString(@"MessagePackSerializer");
        if (mpSerCls) {
            Method m = class_getInstanceMethod(mpSerCls, NSSelectorFromString(@"unpackData:onlyStringKeys:error:"));
            if (m) {
                gOrigMsgPackSerializerUnpack = (id (*)(id, SEL, NSData *, BOOL, NSError * __autoreleasing *))method_getImplementation(m);
                method_setImplementation(m, (IMP)VKST_MsgPackSerializerUnpack);
            }
        }

        gOrigProcessContextMut = [NSMutableDictionary dictionary];
        gOrigNoParamBoolMut = [NSMutableDictionary dictionary];
        gOrigVoid0Mut = [NSMutableDictionary dictionary];
        gOrigVoid1ObjMut = [NSMutableDictionary dictionary];

        SEL selProc = NSSelectorFromString(@"process:context:");
        for (NSString *cn in @[
            @"VKFeedAds", @"_TtC7KUCedar13VKFeedAdsItem", @"_TtC7KUCedar17VKFeedAdsItemCard",
            @"StoryAds", @"StoryAdsSettings", @"PromoStoryData", @"FullscreenBanner",
            @"FullscreenBannerItem", @"StickersPromotionItem",
            @"VKAccountInfoAudioAdParams"
        ]) {
            VKSTHookIntoMap(gOrigProcessContextMut, NSClassFromString(cn), selProc, (IMP)VKST_ProcessContextBlocked);
        }

        Class vkFeedAdsCls = NSClassFromString(@"VKFeedAds");
        if (vkFeedAdsCls) {
            for (NSString *s in @[@"tryAppLovin", @"tryYandex"]) {
                VKSTHookIntoMap(gOrigNoParamBoolMut, vkFeedAdsCls, NSSelectorFromString(s), (IMP)VKST_AdNoWhenEnabled);
            }
        }
        VKSTHookIntoMap(gOrigNoParamBoolMut, NSClassFromString(@"StoryAdsState"), NSSelectorFromString(@"shouldPresent"), (IMP)VKST_AdNoWhenEnabled);
        Class alnCls = NSClassFromString(@"ALNAudioAdProvider");
        if (alnCls) {
            for (NSString *s in @[
                @"isAudioAdAvailable", @"prerollAllowed", @"midrollAllowed", @"postrollAllowed",
                @"isPrerollAllowed", @"isMidrollAllowed", @"isPostrollAllowed"
            ]) {
                VKSTHookIntoMap(gOrigNoParamBoolMut, alnCls, NSSelectorFromString(s), (IMP)VKST_AdNoWhenEnabled);
            }
        }
        Class mtAudioProvCls = NSClassFromString(@"MyTargetAudioPlayerAdsProvider");
        if (mtAudioProvCls) {
            VKSTHookIntoMap(gOrigNoParamBoolMut, mtAudioProvCls, NSSelectorFromString(@"hasImageBanner"), (IMP)VKST_AdNoWhenEnabled);
            IMP origReq = NULL;
            if (VKSTHookInstanceMethod(mtAudioProvCls, NSSelectorFromString(@"requestAdForDuration:userId:params:player:"), (IMP)VKST_AudioReqAd, &origReq)) {
                gOrigAudioReqAd = (void (*)(id, SEL, double, id, id, id))origReq;
            }
            for (NSString *s in @[@"startPreroll", @"startPostroll", @"showImageBanner"]) {
                VKSTHookIntoMap(gOrigVoid0Mut, mtAudioProvCls, NSSelectorFromString(s), (IMP)VKST_AdVoid0WhenEnabled);
            }
            VKSTHookIntoMap(gOrigVoid1ObjMut, mtAudioProvCls, NSSelectorFromString(@"startMidrollWithPoint:"), (IMP)VKST_AdVoid1ObjWhenEnabled);
        }
        Class mtAudioBannerCls = NSClassFromString(@"_TtC12ZQGaleMeadow21MyTargetAudioBannerAd");
        if (mtAudioBannerCls) {
            IMP origLoad = NULL;
            if (VKSTHookInstanceMethod(mtAudioBannerCls, NSSelectorFromString(@"load"), (IMP)VKST_AudioBannerLoad, &origLoad)) {
                gOrigAudioBannerLoad = (void (*)(id, SEL))origLoad;
            }
        }

        SEL selLoad = NSSelectorFromString(@"load");
        SEL selLoadBid = NSSelectorFromString(@"loadFromBid:");
        for (NSString *cn in @[
            @"MTRGNativeAd", @"MTRGNativeBannerAd", @"MTRGInstreamAd",
            @"MTRGInstreamAudioAd", @"MTRGAdView", @"MTRGInterstitialAd", @"MTRGRewardedAd"
        ]) {
            Class c = NSClassFromString(cn);
            if (!c) continue;
            VKSTHookIntoMap(gOrigVoid0Mut, c, selLoad, (IMP)VKST_MTRGLoad);
            VKSTHookIntoMap(gOrigVoid1ObjMut, c, selLoadBid, (IMP)VKST_MTRGLoadFromBid);
        }
        SEL selLoadComp = NSSelectorFromString(@"loadWithCompletionBlock:");
        for (NSString *cn in @[@"MTRGNativeAdLoader", @"MTRGNativeBannerAdLoader"]) {
            VKSTHookIntoMap(gOrigVoid1ObjMut, NSClassFromString(cn), selLoadComp, (IMP)VKST_MTRGLoaderLoadCompletion);
        }
        gOrigProcessContextMap = [gOrigProcessContextMut copy];
        gOrigNoParamBoolMap = [gOrigNoParamBoolMut copy];
        gOrigVoid0Map = [gOrigVoid0Mut copy];
        gOrigVoid1ObjMap = [gOrigVoid1ObjMut copy];
        gOrigProcessContextMut = nil;
        gOrigNoParamBoolMut = nil;
        gOrigVoid0Mut = nil;
        gOrigVoid1ObjMut = nil;
        Class ymaLoaderCls = NSClassFromString(@"YMANativeAdLoader");
        if (ymaLoaderCls) {
            Method m1 = class_getInstanceMethod(ymaLoaderCls, NSSelectorFromString(@"loadAdWith:options:completionHandler:"));
            if (m1) {
                gOrigYMALoadWith = (void (*)(id, SEL, id, id, void (^)(id, NSError *)))method_getImplementation(m1);
                method_setImplementation(m1, (IMP)VKST_YMALoadWith);
            }
            Method m2 = class_getInstanceMethod(ymaLoaderCls, NSSelectorFromString(@"loadAdWithAdUnitID:readyResponse:options:completionHandler:"));
            if (m2) {
                gOrigYMALoadAdUnit = (void (*)(id, SEL, id, id, id, void (^)(id, NSError *)))method_getImplementation(m2);
                method_setImplementation(m2, (IMP)VKST_YMALoadAdUnit);
            }
        }

        Class svcLocCls = NSClassFromString(@"VKSASimpleServiceLocator");
        if (svcLocCls) {
            Method m = class_getInstanceMethod(svcLocCls, NSSelectorFromString(@"init"));
            if (m) {
                gOrigServiceLocatorInit = (id (*)(id, SEL))method_getImplementation(m);
                method_setImplementation(m, (IMP)VKST_ServiceLocatorInit);
            }
        }
        Class nfCacheCls = NSClassFromString(@"NewsFeedFileCache");
        if (nfCacheCls) {
            Method m = class_getInstanceMethod(nfCacheCls, NSSelectorFromString(@"initWithConfig:identifier:viewedFeedItemsCache:parser:"));
            if (m) {
                gOrigFeedCacheInit = (id (*)(id, SEL, id, id, id, id))method_getImplementation(m);
                method_setImplementation(m, (IMP)VKST_FeedCacheInit);
            }
        }
        Class mosaicCls = NSClassFromString(@"_TtC16AIKestrelMistral24ShowcaseMenuMosaicLayout");
        if (mosaicCls) {
            Method mPrep = class_getInstanceMethod(mosaicCls, NSSelectorFromString(@"prepareLayout"));
            if (mPrep) {
                gOrigMosaicPrepareLayout = (void (*)(id, SEL))method_getImplementation(mPrep);
                method_setImplementation(mPrep, (IMP)VKST_mosaicPrepareLayout);
            }
            Method mSz = class_getInstanceMethod(mosaicCls, NSSelectorFromString(@"collectionViewContentSize"));
            if (mSz) {
                gOrigMosaicContentSize = (CGSize (*)(id, SEL))method_getImplementation(mSz);
                method_setImplementation(mSz, (IMP)VKST_mosaicContentSizeFooterSafe);
            }
            Method mRect = class_getInstanceMethod(mosaicCls, NSSelectorFromString(@"layoutAttributesForElementsInRect:"));
            if (mRect) {
                gOrigMosaicAttrsInRect = (NSArray<UICollectionViewLayoutAttributes *> *(*)(id, SEL, CGRect))method_getImplementation(mRect);
                method_setImplementation(mRect, (IMP)VKST_mosaicAttrsInRectFooterSafe);
            }
            Method mItem = class_getInstanceMethod(mosaicCls, NSSelectorFromString(@"layoutAttributesForItemAtIndexPath:"));
            if (mItem) {
                gOrigMosaicAttrsAtIndexPath = (UICollectionViewLayoutAttributes *(*)(id, SEL, NSIndexPath *))method_getImplementation(mItem);
                method_setImplementation(mItem, (IMP)VKST_mosaicAttrsAtIndexPath);
            }
            Method mSupp = class_getInstanceMethod(mosaicCls, NSSelectorFromString(@"layoutAttributesForSupplementaryViewOfKind:atIndexPath:"));
            if (mSupp) {
                gOrigMosaicAttrsForSupp = (UICollectionViewLayoutAttributes *(*)(id, SEL, NSString *, NSIndexPath *))method_getImplementation(mSupp);
                method_setImplementation(mSupp, (IMP)VKST_mosaicAttrsForSuppFooterSafe);
            }
            Method mDeco = class_getInstanceMethod(mosaicCls, NSSelectorFromString(@"layoutAttributesForDecorationViewOfKind:atIndexPath:"));
            if (mDeco) {
                gOrigMosaicAttrsForDeco = (UICollectionViewLayoutAttributes *(*)(id, SEL, NSString *, NSIndexPath *))method_getImplementation(mDeco);
                method_setImplementation(mDeco, (IMP)VKST_mosaicAttrsForDeco);
            }
        }
        gOrigWidgetFooterVoidMap = [NSMutableDictionary dictionary];
        gOrigWidgetFooterSetHiddenMap = [NSMutableDictionary dictionary];
        gOrigWidgetFooterSetAlphaMap = [NSMutableDictionary dictionary];
        for (NSString *footerClsName in @[@"_TtC16AIKestrelMistral24WidgetSettingsFooterView", @"_TtC16AIKestrelMistral18ShowcaseFooterView"]) {
            Class fc = NSClassFromString(footerClsName);
            if (!fc) continue;
            VKSTHookIntoMap(gOrigWidgetFooterVoidMap, fc, @selector(layoutSubviews), (IMP)VKST_widgetFooterVoidHook);
            VKSTHookIntoMap(gOrigWidgetFooterVoidMap, fc, @selector(didMoveToWindow), (IMP)VKST_widgetFooterVoidHook);
            VKSTHookIntoMap(gOrigWidgetFooterSetHiddenMap, fc, @selector(setHidden:), (IMP)VKST_widgetFooterSetHidden);
            VKSTHookIntoMap(gOrigWidgetFooterSetAlphaMap, fc, @selector(setAlpha:), (IMP)VKST_widgetFooterSetAlpha);
        }
        Class showcaseVCCls = NSClassFromString(@"VKSAShowcaseMenuViewController");
        if (showcaseVCCls) {
            IMP origWillLayout = NULL;
            if (VKSTHookInstanceMethod(showcaseVCCls, @selector(viewWillLayoutSubviews), (IMP)VKST_showcaseVCViewWillLayout, &origWillLayout)) {
                gOrigShowcaseVCViewWillLayout = (void (*)(id, SEL))origWillLayout;
            }
        }

        Class mpEncCls = NSClassFromString(@"KITHTTPMultipartFormEncoder");
        if (mpEncCls) {
            IMP origAddData = NULL;
            if (VKSTHookInstanceMethod(mpEncCls, NSSelectorFromString(@"addFileData:name:fileName:mimeType:"), (IMP)VKST_KITMultipartAddFileData, &origAddData)) {
                gOrigKITMultipartAddFileData = (void (*)(id, SEL, NSData *, NSString *, NSString *, NSString *))origAddData;
            }
            IMP origAddURL = NULL;
            if (VKSTHookInstanceMethod(mpEncCls, NSSelectorFromString(@"addFileURL:name:fileName:mimeType:"), (IMP)VKST_KITMultipartAddFileURL, &origAddURL)) {
                gOrigKITMultipartAddFileURL = (void (*)(id, SEL, NSURL *, NSString *, NSString *, NSString *))origAddURL;
            }
            IMP origAddURLErr = NULL;
            if (VKSTHookInstanceMethod(mpEncCls, NSSelectorFromString(@"addFileURL:name:fileName:mimeType:error:"), (IMP)VKST_KITMultipartAddFileURLErr, &origAddURLErr)) {
                gOrigKITMultipartAddFileURLErr = (BOOL (*)(id, SEL, NSURL *, NSString *, NSString *, NSString *, NSError * __autoreleasing *))origAddURLErr;
            }
        }

        Class mpInfoCls = NSClassFromString(@"KITHTTPMultipartFormFileDataInfo");
        if (mpInfoCls) {
            IMP origInfoInit = NULL;
            if (VKSTHookInstanceMethod(mpInfoCls, NSSelectorFromString(@"initWithName:fileName:mimeType:data:"), (IMP)VKST_KITMultipartFileDataInit, &origInfoInit)) {
                gOrigKITMultipartFileDataInit = (id (*)(id, SEL, NSString *, NSString *, NSString *, NSData *))origInfoInit;
            }
        }

        IMP origAVExp = NULL;
        if (VKSTHookInstanceMethod([AVAssetExportSession class], @selector(exportAsynchronouslyWithCompletionHandler:), (IMP)VKST_AVExportAsync, &origAVExp)) {
            gOrigAVExportAsync = (void (*)(id, SEL, void (^)(void)))origAVExp;
        }

        Class bmExpCls = NSClassFromString(@"BMAVAssetExportSession");
        if (bmExpCls) {
            IMP origBM = NULL;
            if (VKSTHookInstanceMethod(bmExpCls, NSSelectorFromString(@"exportAsynchronouslyWithCompletionHandler:"), (IMP)VKST_BMExportAsync, &origBM)) {
                gOrigBMExportAsync = (void (*)(id, SEL, void (^)(void)))origBM;
            }
        }

        Class sdExpCls = NSClassFromString(@"SDAVAssetExportSession");
        if (sdExpCls) {
            IMP origSD = NULL;
            if (VKSTHookInstanceMethod(sdExpCls, NSSelectorFromString(@"exportAsynchronouslyWithCompletionHandler:"), (IMP)VKST_SDExportAsync, &origSD)) {
                gOrigSDExportAsync = (void (*)(id, SEL, void (^)(void)))origSD;
            }
        }

        IMP origAWSet = NULL;
        if (VKSTHookInstanceMethod([AVAssetWriter class], @selector(setMetadata:), (IMP)VKST_AVWriterSetMeta, &origAWSet)) {
            gOrigAVWriterSetMeta = (void (*)(id, SEL, NSArray *))origAWSet;
        }
        IMP origAWStart = NULL;
        if (VKSTHookInstanceMethod([AVAssetWriter class], @selector(startWriting), (IMP)VKST_AVWriterStart, &origAWStart)) {
            gOrigAVWriterStart = (BOOL (*)(id, SEL))origAWStart;
        }
        IMP origAWInSet = NULL;
        if (VKSTHookInstanceMethod([AVAssetWriterInput class], @selector(setMetadata:), (IMP)VKST_AVWriterInputSetMeta, &origAWInSet)) {
            gOrigAVWriterInputSetMeta = (void (*)(id, SEL, NSArray *))origAWInSet;
        }

        VKSTInstallBgPlaybackHooks();
        VKSTInstallClipsAdHooks();
        VKSTInstallDisableVPNChecks();
        [VKSTLogger startConnectionMonitoringIfNeeded];

        VKSTLog(@"INIT", @"hooks kitClient=%d kitResp=%d mp=%d mpSer=%d dsui=%d vaTab=%d svcLoc=%d mosaic=%d yma=%d",
                kitClient != nil, kitResp != nil, mpCls != nil, mpSerCls != nil, dsuiCfg != nil,
                vaTabCls != nil, svcLocCls != nil, mosaicCls != nil, ymaLoaderCls != nil);
    }
}
