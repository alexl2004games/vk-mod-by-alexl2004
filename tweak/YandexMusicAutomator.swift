import Foundation
import UIKit
import WebKit

@MainActor
@objc(VKSTYandexSwiftAutomator)
public final class VKSTYandexSwiftAutomator: NSObject, WKNavigationDelegate, WKUIDelegate {
    @objc public static let shared = VKSTYandexSwiftAutomator()

    @objc public private(set) var phaseRaw: Int = 0
    @objc public private(set) var statusMessage: String = "Выберите скачанный альбом"
    @objc public private(set) var progress: Double = 0.0
    @objc public private(set) var activeAlbumName: String?
    @objc public private(set) var completedPlaylistURL: URL?
    @objc public private(set) var completedUploadedCount: Int = 0
    @objc public private(set) var failureReason: String?

    private static let didChangeNotification = Notification.Name("VKSTYandexAutomatorDidChangeNotification")
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let automationHelperScript = #"""
    (function() {
        'use strict';
        if (window.__vkmYandexAutoInstalled) return;
        window.__vkmYandexAutoInstalled = true;

        function defineProp(target, prop, value) {
            try {
                Object.defineProperty(target, prop, {
                    get: function() { return value; },
                    configurable: true
                });
            } catch (e) {}
        }

        defineProp(Navigator.prototype, 'platform', 'MacIntel');
        defineProp(Navigator.prototype, 'maxTouchPoints', 0);
        defineProp(Navigator.prototype, 'vendor', 'Google Inc.');
        defineProp(Navigator.prototype, 'userAgentData', {
            brands: [
                { brand: 'Chromium', version: '131' },
                { brand: 'Google Chrome', version: '131' },
                { brand: 'Not_A Brand', version: '24' }
            ],
            mobile: false,
            platform: 'macOS',
            getHighEntropyValues: function() {
                return Promise.resolve({
                    architecture: 'arm',
                    bitness: '64',
                    mobile: false,
                    model: '',
                    platform: 'macOS',
                    platformVersion: '15.0.0'
                });
            }
        });
        try {
            defineProp(Screen.prototype, 'width', 1440);
            defineProp(Screen.prototype, 'height', 900);
            defineProp(Screen.prototype, 'availWidth', 1440);
            defineProp(Screen.prototype, 'availHeight', 875);
        } catch (e) {}

        var origMatchMedia = window.matchMedia ? window.matchMedia.bind(window) : null;
        if (origMatchMedia) {
            window.matchMedia = function(query) {
                var mql = origMatchMedia(query);
                var q = String(query || '').toLowerCase();
                var override = null;
                if (q.indexOf('pointer: coarse') !== -1 || q.indexOf('any-pointer: coarse') !== -1 || q.indexOf('hover: none') !== -1) {
                    override = false;
                } else if (q.indexOf('pointer: fine') !== -1 || q.indexOf('any-pointer: fine') !== -1 || q.indexOf('hover: hover') !== -1) {
                    override = true;
                }
                if (override === null) return mql;
                return {
                    matches: override,
                    media: mql.media,
                    onchange: null,
                    addListener: function() {},
                    removeListener: function() {},
                    addEventListener: function() {},
                    removeEventListener: function() {},
                    dispatchEvent: function() { return false; }
                };
            };
        }

        window.__vkmYandexActiveUploads = 0;
        window.__vkmYandexCompletedUploads = 0;
        window.__vkmYandexFailedUploads = 0;
        window.__vkmYandexTargetOk = 0;
        window.__vkmYandexTargetFail = 0;
        window.__vkmYandexNetLog = [];
        window.__vkmYandexResetUploadCounters = function() {
            window.__vkmYandexActiveUploads = 0;
            window.__vkmYandexCompletedUploads = 0;
            window.__vkmYandexFailedUploads = 0;
            window.__vkmYandexTargetOk = 0;
            window.__vkmYandexTargetFail = 0;
        };
        window.__vkmYandexDrainNetLog = function() {
            var out = window.__vkmYandexNetLog.slice();
            window.__vkmYandexNetLog = [];
            return out;
        };
        function shortUrl(urlStr) {
            try {
                var u = new URL(String(urlStr || ''), location.href);
                return u.host + u.pathname;
            } catch (e) {
                return String(urlStr || '').slice(0, 100);
            }
        }
        function pushNetLog(line) {
            if (window.__vkmYandexNetLog.length >= 250) window.__vkmYandexNetLog.shift();
            window.__vkmYandexNetLog.push(line);
        }
        function isTargetReq(urlStr) {
            return String(urlStr || '').toLowerCase().indexOf('upload-target') !== -1;
        }
        function isUploadReq(urlStr, method, body) {
            var m = String(method || 'GET').toUpperCase();
            if (m !== 'POST' && m !== 'PUT') return false;
            var u = String(urlStr || '').toLowerCase();
            if (u.indexOf('ugc') !== -1 || u.indexOf('upload') !== -1) return true;
            try {
                if (body && (body instanceof FormData || body instanceof Blob || body instanceof File)) return true;
            } catch (e) {}
            return false;
        }
        function isInterestingReq(urlStr, method, body) {
            if (isUploadReq(urlStr, method, body)) return true;
            var m = String(method || 'GET').toUpperCase();
            var u = String(urlStr || '').toLowerCase();
            return (m === 'POST' || m === 'PUT') && (u.indexOf('playlist') !== -1 || u.indexOf('track') !== -1 || u.indexOf('cover') !== -1);
        }
        if (typeof window.fetch === 'function') {
            var origFetch = window.fetch.bind(window);
            window.fetch = function(input, init) {
                var urlStr = typeof input === 'string' ? input : (input && input.url ? input.url : '');
                var method = (init && init.method) || (input && input.method) || 'GET';
                var body = init && init.body;
                var tracked = isUploadReq(urlStr, method, body);
                var target = isTargetReq(urlStr);
                var interesting = isInterestingReq(urlStr, method, body);
                var t0 = Date.now();
                var fetchArgs = Array.prototype.slice.call(arguments);
                var abortTimer = null;
                if (tracked && typeof AbortController === 'function') {
                    var hasSignal = (init && init.signal) || (input && typeof input === 'object' && input.signal);
                    if (!hasSignal) {
                        var ctrl = new AbortController();
                        var nextInit = init ? Object.assign({}, init, { signal: ctrl.signal }) : { signal: ctrl.signal };
                        fetchArgs = [input, nextInit];
                        abortTimer = setTimeout(function() {
                            try { ctrl.abort(); } catch (e) {}
                        }, 90000);
                    }
                }
                if (tracked) window.__vkmYandexActiveUploads++;
                return origFetch.apply(this, fetchArgs).then(function(r) {
                    if (abortTimer) { clearTimeout(abortTimer); abortTimer = null; }
                    var ms = Date.now() - t0;
                    if (tracked) {
                        window.__vkmYandexActiveUploads = Math.max(0, window.__vkmYandexActiveUploads - 1);
                        if (r && r.ok) {
                            window.__vkmYandexCompletedUploads++;
                            if (target) {
                                window.__vkmYandexTargetOk++;
                                try { window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vkmYandexEvent && window.webkit.messageHandlers.vkmYandexEvent.postMessage('target_ok'); } catch (e) {}
                            }
                        } else {
                            window.__vkmYandexFailedUploads++;
                            if (target) {
                                window.__vkmYandexTargetFail++;
                                try { window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vkmYandexEvent && window.webkit.messageHandlers.vkmYandexEvent.postMessage('target_fail'); } catch (e) {}
                            }
                        }
                    }
                    if (interesting) {
                        var st = r ? r.status : -1;
                        pushNetLog('fetch ' + method + ' ' + shortUrl(urlStr) + ' -> ' + st + ' (' + ms + 'ms)' + (tracked ? ' [tracked]' : ''));
                    }
                    return r;
                }, function(err) {
                    if (abortTimer) { clearTimeout(abortTimer); abortTimer = null; }
                    var ms = Date.now() - t0;
                    if (tracked) {
                        window.__vkmYandexActiveUploads = Math.max(0, window.__vkmYandexActiveUploads - 1);
                        window.__vkmYandexFailedUploads++;
                        if (target) window.__vkmYandexTargetFail++;
                    }
                    if (interesting) {
                        pushNetLog('fetch ' + method + ' ' + shortUrl(urlStr) + ' -> ERR (' + ms + 'ms) ' + String(err).slice(0, 120));
                    }
                    throw err;
                });
            };
        }
        if (window.XMLHttpRequest && XMLHttpRequest.prototype) {
            var origXhrOpen = XMLHttpRequest.prototype.open;
            var origXhrSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.open = function(method, url) {
                this.__vkmMethod = method;
                this.__vkmUrl = url;
                return origXhrOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function(body) {
                var tracked = isUploadReq(this.__vkmUrl, this.__vkmMethod, body);
                var target = isTargetReq(this.__vkmUrl);
                var interesting = isInterestingReq(this.__vkmUrl, this.__vkmMethod, body);
                var t0 = Date.now();
                if (tracked || interesting) {
                    if (tracked) {
                        window.__vkmYandexActiveUploads++;
                        try { if (!this.timeout) this.timeout = 90000; } catch (e) {}
                    }
                    var selfXhr = this;
                    var done = false;
                    var dec = function(evName) {
                        if (done) return;
                        done = true;
                        var ms = Date.now() - t0;
                        var ok = (selfXhr.status >= 200 && selfXhr.status < 300);
                        if (tracked) {
                            window.__vkmYandexActiveUploads = Math.max(0, window.__vkmYandexActiveUploads - 1);
                            if (ok) {
                                window.__vkmYandexCompletedUploads++;
                                if (target) {
                                    window.__vkmYandexTargetOk++;
                                    try { window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vkmYandexEvent && window.webkit.messageHandlers.vkmYandexEvent.postMessage('target_ok'); } catch (e) {}
                                }
                            } else {
                                window.__vkmYandexFailedUploads++;
                                if (target) {
                                    window.__vkmYandexTargetFail++;
                                    try { window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vkmYandexEvent && window.webkit.messageHandlers.vkmYandexEvent.postMessage('target_fail'); } catch (e) {}
                                }
                            }
                        }
                        pushNetLog('xhr(' + evName + ') ' + selfXhr.__vkmMethod + ' ' + shortUrl(selfXhr.__vkmUrl) + ' -> ' + selfXhr.status + ' (' + ms + 'ms)' + (tracked ? ' [tracked]' : ''));
                    };
                    this.addEventListener('loadend', function() { dec('loadend'); });
                    this.addEventListener('error', function() { dec('error'); });
                    this.addEventListener('abort', function() { dec('abort'); });
                    this.addEventListener('timeout', function() { dec('timeout'); });
                }
                return origXhrSend.apply(this, arguments);
            };
        }

        window.__vkmYandexIsUploaderIdle = function() {
            if (window.__vkmYandexActiveUploads > 0) return false;
            var btn = document.querySelector('[data-test-id="PLAYLIST_HEADER_UPLOAD_UGC_BUTTON"]');
            if (btn && (btn.getAttribute('aria-busy') === 'true' || btn.disabled)) return false;
            var input = document.querySelector('form[class*="PageHeaderPlaylistUgcUploadButton"] input[type="file"]')
                || document.querySelector('input[type="file"][accept*="audio"]');
            if (!input || input.disabled) return false;
            return true;
        };

        window.__vkmYandexUploadStats = function() {
            return {
                idle: window.__vkmYandexIsUploaderIdle(),
                active: window.__vkmYandexActiveUploads || 0,
                completed: window.__vkmYandexCompletedUploads || 0,
                failed: window.__vkmYandexFailedUploads || 0,
                targetOk: window.__vkmYandexTargetOk || 0,
                targetFail: window.__vkmYandexTargetFail || 0
            };
        };

        window.__vkmYandexDomSummary = function() {
            var input = document.querySelector('form[class*="PageHeaderPlaylistUgcUploadButton"] input[type="file"]')
                || document.querySelector('input[type="file"][accept*="audio"]');
            var btn = document.querySelector('[data-test-id="PLAYLIST_HEADER_UPLOAD_UGC_BUTTON"]');
            var tracks = document.querySelectorAll('[data-test-id="TRACK_ITEM"], [data-test-id="PLAYLIST_TRACK"], [class*="HorizontalCardContainer"], [role="listitem"]');
            var toasts = [];
            var alertEls = document.querySelectorAll('[role="alert"], [class*="Toast"], [class*="Notification"]');
            for (var i = 0; i < alertEls.length && toasts.length < 3; i++) {
                var t = (alertEls[i].textContent || '').replace(/\s+/g, ' ').trim();
                if (t) toasts.push(t.slice(0, 80));
            }
            return 'url=' + location.pathname
                + ' input=' + (input ? ('multiple=' + !!input.multiple + ',disabled=' + !!input.disabled + ',files=' + (input.files ? input.files.length : 0)) : 'none')
                + ' btnBusy=' + (btn ? (btn.getAttribute('aria-busy') || 'null') : 'none')
                + ' domTracks=' + tracks.length
                + (toasts.length ? (' toasts=[' + toasts.join(' | ') + ']') : '');
        };

        function findCreatePlaylistButton() {
            var exact = document.querySelector('button[data-test-id="CREATE_PLAYLIST_BUTTON"], a[data-test-id="CREATE_PLAYLIST_BUTTON"]');
            if (exact) return exact;
            var labeled = document.querySelector('button[aria-label="Create playlist"], button[aria-label="Создать плейлист"], button[aria-label*="Создать плейлист"]');
            if (labeled) return labeled;
            var btns = document.querySelectorAll('button, a[role="button"]');
            for (var i = 0; i < btns.length; i++) {
                var txt = (btns[i].textContent || '').trim().toLowerCase();
                if (txt === 'создать плейлист' || txt === 'новый плейлист' || txt === 'create playlist' || txt === 'new playlist') return btns[i];
            }
            return null;
        }

        window.__vkmYandexProbe = function() {
            var host = (location.hostname || '').toLowerCase();
            if (host.indexOf('passport.yandex') !== -1 || host.indexOf('id.yandex') !== -1) return 'needs_login';
            if (findCreatePlaylistButton()) return 'ready_collection';
            var uploadBtn = document.querySelector('[data-test-id="PLAYLIST_HEADER_UPLOAD_UGC_BUTTON"]');
            if (uploadBtn) return 'ready_playlist';
            var playlistsLink = document.querySelector('a[href="/collection/playlists"], a[href$="/collection/playlists"]');
            if (playlistsLink && (location.pathname || '').indexOf('/collection/playlists') === -1) {
                playlistsLink.click();
                return 'loading';
            }
            var loginBtn = document.querySelector('[data-test-id="LOGIN_BUTTON"], [data-test-id="NAVBAR_LOGIN_BUTTON"], a[href*="passport.yandex"]');
            if (loginBtn) return 'needs_login';
            var allBtns = document.querySelectorAll('a, button');
            for (var i = 0; i < allBtns.length; i++) {
                var t = (allBtns[i].textContent || '').trim().toLowerCase();
                if (t === 'войти' || t === 'log in' || t === 'sign in') return 'needs_login';
            }
            return 'loading';
        };

        window.__vkmYandexClickCreatePlaylist = function() {
            var btn = findCreatePlaylistButton();
            if (!btn) return 'not_found';
            try { btn.scrollIntoView({ block: 'center' }); } catch (e) {}
            ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function(ev) {
                try { btn.dispatchEvent(new MouseEvent(ev, { bubbles: true, cancelable: true, view: window })); } catch (e) {}
            });
            try { btn.click(); } catch (e) {}
            return 'clicked:' + btn.tagName + ':' + (btn.getAttribute('data-test-id') || '') + ':' + (btn.textContent || '').trim().slice(0, 30);
        };

        window.__vkmYandexHandleCreateModal = function(title) {
            var dialog = document.querySelector('[role="dialog"], [class*="Modal"], [class*="Dialog"]');
            if (!dialog) return 'no_dialog';
            var inp = dialog.querySelector('input[type="text"], input:not([type]), textarea');
            if (inp && title) {
                inp.focus();
                var setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
                if (setter && setter.set) setter.set.call(inp, title); else inp.value = title;
                inp.dispatchEvent(new Event('input', { bubbles: true }));
                inp.dispatchEvent(new Event('change', { bubbles: true }));
            }
            var submit = dialog.querySelector('button[type="submit"]');
            if (!submit) {
                var btns = dialog.querySelectorAll('button');
                for (var i = 0; i < btns.length; i++) {
                    var t = (btns[i].textContent || '').trim().toLowerCase();
                    if (t.indexOf('создать') !== -1 || t.indexOf('сохранить') !== -1 || t.indexOf('create') !== -1) { submit = btns[i]; break; }
                }
            }
            if (submit) { submit.click(); return 'submitted_modal'; }
            return 'dialog_no_submit';
        };

        window.__vkmYandexIsPlaylistReady = function() {
            var uploadBtn = document.querySelector('[data-test-id="PLAYLIST_HEADER_UPLOAD_UGC_BUTTON"]');
            var audioInput = document.querySelector('form[class*="PageHeaderPlaylistUgcUploadButton"] input[type="file"], input[type="file"][accept*="audio"]');
            return !!(uploadBtn || audioInput);
        };

        window.__vkmYandexStartRename = function() {
            var uses = document.querySelectorAll('svg use');
            for (var i = 0; i < uses.length; i++) {
                var href = uses[i].getAttribute('xlink:href') || uses[i].getAttribute('href') || '';
                if (href.indexOf('pencil_xxs') !== -1 || href.indexOf('pencil') !== -1) {
                    var btn = uses[i].closest('button, [role="button"]');
                    if (btn) {
                        btn.click();
                        return true;
                    }
                }
            }
            var fallback = document.querySelector('[data-test-id*="EDIT_TITLE"], [data-test-id*="RENAME"], button[aria-label*="Rename"], button[aria-label*="Переименовать"], button[aria-label*="Изменить название"]');
            if (fallback) {
                fallback.click();
                return true;
            }
            return false;
        };

        window.__vkmYandexCommitRename = function(newTitle) {
            var inputs = document.querySelectorAll('input[type="text"], input:not([type]), textarea');
            var target = null;
            for (var i = 0; i < inputs.length; i++) {
                var el = inputs[i];
                var r = el.getBoundingClientRect();
                if (r.width > 40 && r.height > 14 && !el.disabled && !el.readOnly) {
                    var type = (el.getAttribute('type') || '').toLowerCase();
                    if (type === 'search') continue;
                    target = el;
                    break;
                }
            }
            if (!target) {
                target = document.querySelector('[contenteditable="true"]');
            }
            if (!target) return false;

            target.focus();
            if (target.isContentEditable) {
                target.textContent = newTitle;
                target.dispatchEvent(new Event('input', { bubbles: true }));
            } else {
                var proto = target.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
                var setter = Object.getOwnPropertyDescriptor(proto, 'value') && Object.getOwnPropertyDescriptor(proto, 'value').set;
                if (setter) setter.call(target, newTitle);
                else target.value = newTitle;
                target.dispatchEvent(new Event('input', { bubbles: true }));
                target.dispatchEvent(new Event('change', { bubbles: true }));
            }
            target.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
            target.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
            target.blur();
            return true;
        };

        window.__vkmYandexInjectFile = function(base64Data, filename, mimeType, kind) {
            try {
                var input = null;
                if (kind === 'image') {
                    input = document.querySelector('[data-test-id="PLAYLIST_HEADER_ADD_COVER_BUTTON"] input[type="file"]')
                        || document.querySelector('input[type="file"][accept*="image"]');
                } else {
                    input = document.querySelector('form[class*="PageHeaderPlaylistUgcUploadButton"] input[type="file"]')
                        || document.querySelector('input[type="file"][accept*="audio"]');
                }
                if (!input) return 'no_input';

                var binary = atob(base64Data);
                var len = binary.length;
                var bytes = new Uint8Array(len);
                for (var i = 0; i < len; i++) {
                    bytes[i] = binary.charCodeAt(i);
                }
                var file = new File([bytes], filename, { type: mimeType, lastModified: Date.now() });
                var dt = new DataTransfer();
                dt.items.add(file);
                try { input.value = ''; } catch (e) {}
                input.files = dt.files;
                input.dispatchEvent(new Event('input', { bubbles: true }));
                input.dispatchEvent(new Event('change', { bubbles: true }));
                return 'ok';
            } catch (e) {
                return 'err:' + String(e);
            }
        };

        window.__vkmStagedAudio = [];
        window.__vkmYandexClearStaged = function() {
            window.__vkmStagedAudio = [];
        };
        window.__vkmYandexStageAudio = function(base64Data, filename, mimeType) {
            try {
                var binary = atob(base64Data);
                var len = binary.length;
                var bytes = new Uint8Array(len);
                for (var i = 0; i < len; i++) {
                    bytes[i] = binary.charCodeAt(i);
                }
                var file = new File([bytes], filename, { type: mimeType, lastModified: Date.now() });
                window.__vkmStagedAudio.push(file);
                return window.__vkmStagedAudio.length;
            } catch (e) {
                return -1;
            }
        };
        window.__vkmYandexCommitStagedAudio = function() {
            try {
                var input = document.querySelector('form[class*="PageHeaderPlaylistUgcUploadButton"] input[type="file"]')
                    || document.querySelector('input[type="file"][accept*="audio"]');
                if (!input) return 'no_input';
                if (!window.__vkmStagedAudio || window.__vkmStagedAudio.length === 0) return 'empty';
                var dt = new DataTransfer();
                for (var i = 0; i < window.__vkmStagedAudio.length; i++) {
                    dt.items.add(window.__vkmStagedAudio[i]);
                }
                window.__vkmStagedAudio = [];
                try { input.value = ''; } catch (e) {}
                input.files = dt.files;
                input.dispatchEvent(new Event('input', { bubbles: true }));
                input.dispatchEvent(new Event('change', { bubbles: true }));
                return 'ok';
            } catch (e) {
                window.__vkmStagedAudio = [];
                return 'err:' + String(e);
            }
        };
    })();
    """#

    private final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
        weak var owner: VKSTYandexSwiftAutomator?
        init(owner: VKSTYandexSwiftAutomator) { self.owner = owner }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if let event = message.body as? String {
                Task { @MainActor [weak self] in
                    self?.owner?.handleJSEvent(event)
                }
            }
        }
    }

    private let webView: WKWebView
    private var hiddenHost: UIView?
    private var runTask: Task<Void, Never>?
    private var activeRunToken: UUID?
    private var pendingUploadEvent: String?

    private override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.allowsInlineMediaPlayback = true

        let script = WKUserScript(
            source: Self.automationHelperScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(script)

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        view.customUserAgent = Self.desktopUserAgent
        self.webView = view
        super.init()
        config.userContentController.add(WeakMessageProxy(owner: self), name: "vkmYandexEvent")
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    private func handleJSEvent(_ event: String) {
        pendingUploadEvent = event
    }

    @objc public var isRunning: Bool {
        phaseRaw >= 1 && phaseRaw <= 6 && phaseRaw != 2
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    private func ensureHiddenHostAttached() {
        if hiddenHost?.superview != nil { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        guard let window else { return }
        if hiddenHost == nil {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            host.clipsToBounds = true
            host.alpha = 0.001
            host.isUserInteractionEnabled = false
            webView.frame = CGRect(x: 0, y: 0, width: 1280, height: 900)
            host.addSubview(webView)
            hiddenHost = host
        }
        if let host = hiddenHost {
            window.addSubview(host)
        }
    }

    private func safeURLString(_ url: URL?) -> String {
        guard let url else { return "nil" }
        let host = url.host ?? ""
        return host + url.path
    }

    private func releaseWebViewMemory() {
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        hiddenHost?.removeFromSuperview()
        hiddenHost = nil
    }

    private func readLocalFileData(at url: URL) -> Data? {
        if let bookmark = UserDefaults.standard.data(forKey: "vkm_music_folder_bookmark") {
            var isStale = false
            if let root = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                let accessed = root.startAccessingSecurityScopedResource()
                defer { if accessed { root.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }
        }
        return try? Data(contentsOf: url)
    }

    @objc public func cancel() {
        VKSTLogger.log("YANDEX", "cancel() called (phase=\(phaseRaw))")
        activeRunToken = nil
        runTask?.cancel()
        runTask = nil
        releaseWebViewMemory()
        phaseRaw = 0
        progress = 0
        statusMessage = "Отменено"
        failureReason = nil
        notifyChanged()
    }

    @objc(uploadAlbumWithName:audioFiles:coverURL:)
    public func uploadAlbum(name: String, audioFiles: [URL], coverURL: URL?) {
        VKSTLogger.log("YANDEX", "uploadAlbum start: '\(name)' files=\(audioFiles.count) cover=\(coverURL?.lastPathComponent ?? "none")")
        let previousTask = runTask
        previousTask?.cancel()
        let token = UUID()
        activeRunToken = token
        ensureHiddenHostAttached()
        activeAlbumName = name
        completedPlaylistURL = nil
        completedUploadedCount = 0
        failureReason = nil
        runTask = Task { [weak self] in
            await previousTask?.value
            guard let self, !Task.isCancelled, self.activeRunToken == token else { return }
            await self.executePipeline(name: name, audioFiles: audioFiles, coverURL: coverURL, token: token)
        }
    }

    private func isRunActive(_ token: UUID) -> Bool {
        activeRunToken == token && !Task.isCancelled
    }

    private func fail(_ reason: String) {
        VKSTLogger.log("YANDEX", "FAIL: \(reason) url=\(safeURLString(webView.url))")
        failureReason = reason
        statusMessage = reason
        phaseRaw = 8
        notifyChanged()
        releaseWebViewMemory()
    }

    private func flushJSNetLogs() async {
        guard VKSTLogger.isEnabled() else { return }
        if let lines = try? await webView.evaluateJavaScript("window.__vkmYandexDrainNetLog ? window.__vkmYandexDrainNetLog() : []") as? [String] {
            for line in lines {
                VKSTLogger.log("YANDEX_NET", line)
            }
        }
    }

    private func logDomSummary(_ tag: String) async {
        guard VKSTLogger.isEnabled() else { return }
        if let summary = try? await webView.evaluateJavaScript("window.__vkmYandexDomSummary ? window.__vkmYandexDomSummary() : 'no_helper'") as? String {
            VKSTLogger.log("YANDEX_DOM", "\(tag): \(summary)")
        }
    }

    private func executePipeline(name: String, audioFiles: [URL], coverURL: URL?, token: UUID) async {
        guard !audioFiles.isEmpty else {
            fail("В выбранном альбоме нет аудиофайлов")
            return
        }

        BackgroundTransferKeeper.shared.begin()
        defer { BackgroundTransferKeeper.shared.end() }

        let total = audioFiles.count
        if VKSTLogger.isEnabled() {
            let sample = audioFiles.prefix(5).map { $0.lastPathComponent }.joined(separator: ", ")
            VKSTLogger.log("YANDEX", "pipeline start total=\(total) sample=[\(sample)]")
        }
        phaseRaw = 1
        progress = 0.05
        statusMessage = "Проверка входа в Яндекс Музыку…"
        notifyChanged()

        let collectionURL = URL(string: "https://music.yandex.ru/collection/playlists")!
        var req = URLRequest(url: collectionURL, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        webView.load(req)

        var probeState = "loading"
        var probeAttempts = 0
        for attempt in 0..<40 {
            guard isRunActive(token) else { return }
            probeAttempts = attempt + 1
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard isRunActive(token) else { return }
            if let result = try? await webView.evaluateJavaScript("window.__vkmYandexProbe ? window.__vkmYandexProbe() : 'loading'") as? String {
                probeState = result
                if probeState == "ready_collection" || probeState == "needs_login" {
                    break
                }
            }
        }
        guard isRunActive(token) else { return }
        VKSTLogger.log("YANDEX", "step1 probe=\(probeState) attempts=\(probeAttempts) url=\(safeURLString(webView.url))")

        if probeState == "needs_login" {
            phaseRaw = 2
            statusMessage = "Нужен вход в аккаунт Яндекса"
            releaseWebViewMemory()
            notifyChanged()
            return
        }

        if probeState != "ready_collection" {
            fail("Не удалось открыть «Коллекцию» Яндекс Музыки.")
            return
        }

        phaseRaw = 3
        progress = 0.14
        statusMessage = "Создание плейлиста «\(name)»…"
        notifyChanged()

        let clickRes = (try? await webView.evaluateJavaScript("window.__vkmYandexClickCreatePlaylist ? window.__vkmYandexClickCreatePlaylist() : 'missing'") as? String) ?? "nil"
        guard isRunActive(token) else { return }
        VKSTLogger.log("YANDEX", "step2 createClick=\(clickRes)")
        if !clickRes.hasPrefix("clicked:") {
            fail("Кнопка создания плейлиста не найдена.")
            return
        }

        var playlistReady = false
        var handledModal = false
        for attempt in 0..<30 {
            guard isRunActive(token) else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard isRunActive(token) else { return }
            if !handledModal && attempt == 3 {
                let modalRes = (try? await webView.callAsyncJavaScript(
                    "return window.__vkmYandexHandleCreateModal ? window.__vkmYandexHandleCreateModal(t) : 'missing';",
                    arguments: ["t": name],
                    in: nil,
                    contentWorld: .page
                ) as? String) ?? "nil"
                guard isRunActive(token) else { return }
                VKSTLogger.log("YANDEX", "step3 modalRes=\(modalRes)")
                if modalRes == "submitted_modal" { handledModal = true }
            }
            if let ready = try? await webView.evaluateJavaScript("window.__vkmYandexIsPlaylistReady ? window.__vkmYandexIsPlaylistReady() : false") as? Bool, ready {
                playlistReady = true
                VKSTLogger.log("YANDEX", "step3 playlistReady attempt=\(attempt + 1) url=\(safeURLString(webView.url))")
                break
            }
        }
        guard isRunActive(token) else { return }
        await flushJSNetLogs()
        await logDomSummary("after_create")

        if !playlistReady {
            fail("Плейлист создан, но кнопка загрузки не появилась.")
            return
        }

        phaseRaw = 4
        progress = 0.22
        statusMessage = "Переименование в «\(name)»…"
        notifyChanged()

        let startedRename = (try? await webView.evaluateJavaScript("window.__vkmYandexStartRename ? window.__vkmYandexStartRename() : false") as? Bool) ?? false
        guard isRunActive(token) else { return }
        var committedRename = false
        if startedRename {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard isRunActive(token) else { return }
            committedRename = (try? await webView.callAsyncJavaScript(
                "return window.__vkmYandexCommitRename ? window.__vkmYandexCommitRename(title) : false;",
                arguments: ["title": name],
                in: nil,
                contentWorld: .page
            ) as? Bool) ?? false
            guard isRunActive(token) else { return }
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard isRunActive(token) else { return }
        }
        VKSTLogger.log("YANDEX", "step4 rename started=\(startedRename) committed=\(committedRename)")
        await flushJSNetLogs()

        if let coverURL, let coverData = readLocalFileData(at: coverURL), !coverData.isEmpty {
            guard isRunActive(token) else { return }
            phaseRaw = 5
            progress = 0.28
            statusMessage = "Загрузка обложки…"
            notifyChanged()
            let isPNG = coverData.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let mime = isPNG ? "image/png" : "image/jpeg"
            let uploadCoverName = isPNG ? "cover.png" : "cover.jpg"
            let base64 = coverData.base64EncodedString()
            let coverRes = (try? await webView.callAsyncJavaScript(
                "return window.__vkmYandexInjectFile ? window.__vkmYandexInjectFile(b64, name, mime, 'image') : 'missing';",
                arguments: ["b64": base64, "name": uploadCoverName, "mime": mime],
                in: nil,
                contentWorld: .page
            ) as? String) ?? "nil"
            guard isRunActive(token) else { return }
            VKSTLogger.log("YANDEX", "step5 cover bytes=\(coverData.count) mime=\(mime) res=\(coverRes)")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard isRunActive(token) else { return }
            await flushJSNetLogs()
        }

        let playlistURL = webView.url

        var uploaded = 0
        var failedTracks = 0
        for (index, fileURL) in audioFiles.enumerated() {
            if Task.isCancelled { releaseWebViewMemory(); return }
            let fileName = fileURL.lastPathComponent
            let ext = fileURL.pathExtension.lowercased()
            let mime = ext == "mp3" ? "audio/mpeg" : (ext == "m4a" ? "audio/mp4" : "audio/aac")
            phaseRaw = 6
            progress = max(progress, 0.30 + 0.68 * (Double(index) / Double(max(1, total))))
            statusMessage = "Загрузка трека \(index + 1) из \(total)…"
            notifyChanged()

            var rawSize = 0
            let base64Opt: String? = autoreleasepool {
                guard let d = readLocalFileData(at: fileURL) else { return nil }
                rawSize = d.count
                return d.base64EncodedString()
            }
            guard let base64 = base64Opt, !base64.isEmpty else {
                failedTracks += 1
                VKSTLogger.log("YANDEX", "track #\(index + 1) SKIP unreadable: \(fileName)")
                continue
            }

            var trackUploaded = false
            for attempt in 1...3 {
                if Task.isCancelled { releaseWebViewMemory(); return }
                pendingUploadEvent = nil
                _ = try? await webView.evaluateJavaScript("window.__vkmYandexClearStaged && window.__vkmYandexClearStaged(); window.__vkmYandexResetUploadCounters && window.__vkmYandexResetUploadCounters();")

                let count = (try? await webView.callAsyncJavaScript(
                    "return window.__vkmYandexStageAudio ? window.__vkmYandexStageAudio(b64, name, mime) : -1;",
                    arguments: ["b64": base64, "name": fileName, "mime": mime],
                    in: nil,
                    contentWorld: .page
                ) as? Int) ?? -1
                guard count > 0 else {
                    VKSTLogger.log("YANDEX", "track #\(index + 1) attempt \(attempt) stage FAIL bytes=\(rawSize) count=\(count)")
                    if let playlistURL { _ = await reloadPlaylistPage(playlistURL) }
                    continue
                }

                let commitResult = (try? await webView.evaluateJavaScript("window.__vkmYandexCommitStagedAudio ? window.__vkmYandexCommitStagedAudio() : 'missing'") as? String) ?? "error"
                if commitResult != "ok" {
                    VKSTLogger.log("YANDEX", "track #\(index + 1) attempt \(attempt) commit=\(commitResult)")
                    if let playlistURL { _ = await reloadPlaylistPage(playlistURL) }
                    continue
                }

                var sawActivity = false
                var idleAfterActivity = 0
                var targetOk = 0
                var targetFail = 0
                var activeReqs = 0
                var finalPoll = 0

                for poll in 0..<180 {
                    guard isRunActive(token) else { releaseWebViewMemory(); return }
                    finalPoll = poll + 1
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard isRunActive(token) else { releaseWebViewMemory(); return }
                    if let ev = pendingUploadEvent {
                        pendingUploadEvent = nil
                        if ev == "target_ok" {
                            targetOk = 1
                            trackUploaded = true
                            break
                        } else if ev == "target_fail" {
                            targetFail = 1
                            break
                        }
                    }
                    if let stats = try? await webView.evaluateJavaScript("window.__vkmYandexUploadStats ? window.__vkmYandexUploadStats() : {idle:true,active:0,completed:0,failed:0,targetOk:0,targetFail:0}") as? [String: Any] {
                        let isIdle = (stats["idle"] as? Bool) ?? true
                        activeReqs = (stats["active"] as? Int) ?? 0
                        let completedReqs = (stats["completed"] as? Int) ?? 0
                        let failedReqs = (stats["failed"] as? Int) ?? 0
                        targetOk = (stats["targetOk"] as? Int) ?? 0
                        targetFail = (stats["targetFail"] as? Int) ?? 0
                        if activeReqs > 0 || completedReqs > 0 || failedReqs > 0 { sawActivity = true }
                        if targetOk >= 1 && activeReqs == 0 {
                            trackUploaded = true
                            break
                        }
                        if targetFail > 0 && activeReqs == 0 {
                            break
                        }
                        if !sawActivity && poll >= 12 {
                            break
                        }
                        if sawActivity && isIdle && activeReqs == 0 {
                            idleAfterActivity += 1
                            if idleAfterActivity >= 4 { break }
                        } else {
                            idleAfterActivity = 0
                        }
                    }
                }
                await flushJSNetLogs()
                if trackUploaded {
                    VKSTLogger.log("YANDEX", "track #\(index + 1)/\(total) OK (attempt=\(attempt), polls=\(finalPoll), bytes=\(rawSize)): \(fileName)")
                    break
                } else {
                    VKSTLogger.log("YANDEX", "track #\(index + 1)/\(total) RETRY (attempt=\(attempt)/3, polls=\(finalPoll), active=\(activeReqs), targetOk=\(targetOk), targetFail=\(targetFail), sawAct=\(sawActivity)): \(fileName)")
                    if attempt < 3, let playlistURL {
                        statusMessage = "Переподключение (трек \(index + 1) из \(total))…"
                        notifyChanged()
                        _ = await reloadPlaylistPage(playlistURL)
                    }
                }
            }

            if trackUploaded {
                uploaded += 1
                progress = max(progress, 0.30 + 0.68 * (Double(uploaded) / Double(max(1, total))))
                statusMessage = "Загружено в Яндекс Музыку: \(uploaded) из \(total)…"
                notifyChanged()
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard isRunActive(token) else { releaseWebViewMemory(); return }
            } else {
                failedTracks += 1
                VKSTLogger.log("YANDEX", "track #\(index + 1)/\(total) FAILED after 3 attempts: \(fileName)")
            }
        }

        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard isRunActive(token) else { releaseWebViewMemory(); return }
        await flushJSNetLogs()
        await logDomSummary("final")
        completedPlaylistURL = playlistURL ?? webView.url
        completedUploadedCount = uploaded
        progress = 1.0
        guard isRunActive(token) else { releaseWebViewMemory(); return }
        if failedTracks == 0 {
            statusMessage = "Готово! Загружено треков: \(uploaded) из \(total)"
        } else {
            statusMessage = "Загружено треков: \(uploaded) из \(total) (ошибок: \(failedTracks))"
        }
        VKSTLogger.log("YANDEX", "DONE uploaded=\(uploaded)/\(total) failed=\(failedTracks) url=\(safeURLString(completedPlaylistURL))")
        phaseRaw = 7
        notifyChanged()
        releaseWebViewMemory()
    }

    private func reloadPlaylistPage(_ url: URL) async -> Bool {
        VKSTLogger.log("YANDEX", "reloading playlist page: \(safeURLString(url))")
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        webView.load(req)
        for _ in 0..<30 {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return false }
            if let ready = try? await webView.evaluateJavaScript("window.__vkmYandexIsPlaylistReady ? window.__vkmYandexIsPlaylistReady() : false") as? Bool, ready {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { return false }
                VKSTLogger.log("YANDEX", "playlist page reloaded & ready")
                return true
            }
        }
        VKSTLogger.log("YANDEX", "playlist page reload timed out")
        return false
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        VKSTLogger.log("YANDEX_WK", "didFail: \(error.localizedDescription)")
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        VKSTLogger.log("YANDEX_WK", "didFailProvisional: \(error.localizedDescription)")
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        VKSTLogger.log("YANDEX_WK", "webContentProcessDidTerminate! phase=\(phaseRaw)")
        if isRunning {
            activeRunToken = nil
            runTask?.cancel()
            runTask = nil
            fail("Процесс браузера был завершён системой. Повторите загрузку.")
        }
    }

    private static func isAllowedNavigationURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        let s = url.absoluteString.lowercased()
        if s == "about:blank" || s.hasPrefix("about:srcdoc") { return true }
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        let allowed = ["yandex.ru", "yandex.net", "yandex.com", "yandex.by", "yandex.kz", "ya.ru", "yastatic.net", "yandex.st"]
        return allowed.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if !Self.isAllowedNavigationURL(navigationAction.request.url) {
            decisionHandler(.cancel, preferences)
            return
        }
        preferences.preferredContentMode = .desktop
        preferences.allowsContentJavaScript = true
        decisionHandler(.allow, preferences)
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil && Self.isAllowedNavigationURL(navigationAction.request.url) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
