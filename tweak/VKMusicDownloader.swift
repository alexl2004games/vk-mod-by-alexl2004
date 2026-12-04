import AVFoundation
import Foundation
import UIKit

@objc(VKSTLogger)
public final class VKSTLogger: NSObject {
    private static let prefKey = "vkst_diag_logging_enabled"
    private static let lock = NSLock()
    private static let maxEntries = 4000
    private static var cachedEnabled: Bool = UserDefaults.standard.bool(forKey: prefKey)
    private static var entries: [String] = []
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
    private static let headerFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f
    }()

    @objc public static func isEnabled() -> Bool {
        lock.lock()
        let val = cachedEnabled
        lock.unlock()
        return val
    }

    @objc public static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: prefKey)
        lock.lock()
        let changed = (cachedEnabled != enabled)
        cachedEnabled = enabled
        if enabled && changed {
            let ts = timeFormatter.string(from: Date())
            entries.append("[\(ts)] [LOGGER] Запись диагностических логов включена")
            if entries.count > maxEntries {
                entries.removeFirst(entries.count - maxEntries)
            }
        }
        lock.unlock()
    }

    private static let sensitiveParamRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "((?:^|[?&;\\s])(?:access_token|refresh_token|vk_access_token|token|sid|sig|key|hash|session_id|yandexuid|yandex_login|sk|cookie|secret|password|passwd|auth|oauth|code|pin|captcha_key|phone|email|remixsid|remixnsid|remixdsid|remixstid|L)=)([^&;\\s\"]+)",
        options: [.caseInsensitive]
    )
    private static let sensitiveJsonRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(\"(?:access_token|refresh_token|vk_access_token|token|sid|secret|password|cookie|authorization|session_id|yandexuid|yandex_login|sk|phone|email|oauth)\"\\s*:\\s*\")([^\"]*)(\")",
        options: [.caseInsensitive]
    )
    private static let sensitiveHeaderRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "((?:authorization|cookie|set-cookie)\\s*:\\s*(?:(?:Bearer|OAuth)\\s+)?)([^\\r\\n]+)",
        options: [.caseInsensitive]
    )

    private static func sanitize(_ text: String) -> String {
        var out = text
        if let rx = sensitiveParamRegex, out.contains("=") {
            let r = NSRange(out.startIndex..., in: out)
            out = rx.stringByReplacingMatches(in: out, range: r, withTemplate: "$1***")
        }
        if let rx = sensitiveJsonRegex, out.contains(":") {
            let r = NSRange(out.startIndex..., in: out)
            out = rx.stringByReplacingMatches(in: out, range: r, withTemplate: "$1***$3")
        }
        if let rx = sensitiveHeaderRegex, out.contains(":") {
            let r = NSRange(out.startIndex..., in: out)
            out = rx.stringByReplacingMatches(in: out, range: r, withTemplate: "$1***")
        }
        return out
    }

    @objc(logCategory:message:)
    public static func log(_ category: String, _ message: String) {
        lock.lock()
        guard cachedEnabled else {
            lock.unlock()
            return
        }
        let ts = timeFormatter.string(from: Date())
        let safeMsg = sanitize(message)
        let line = "[\(ts)] [\(category)] \(safeMsg)"
        entries.append(line)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        lock.unlock()
    }

    @objc public static func entryCount() -> Int {
        lock.lock()
        let count = entries.count
        lock.unlock()
        return count
    }

    @objc public static func clear() {
        lock.lock()
        entries.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    private static func prefBool(_ key: String, defaultVal: Bool = true) -> Bool {
        let ud = UserDefaults.standard
        return ud.object(forKey: key) == nil ? defaultVal : ud.bool(forKey: key)
    }

    @objc public static func formattedLogText() -> String {
        lock.lock()
        let enabled = cachedEnabled
        let snapshot = entries
        lock.unlock()

        let info = Bundle.main.infoDictionary ?? [:]
        let shortVer = (info["CFBundleShortVersionString"] as? String) ?? "?"
        let buildVer = (info["CFBundleVersion"] as? String) ?? "?"
        let bundleId = Bundle.main.bundleIdentifier ?? "?"
        let iosVer = ProcessInfo.processInfo.operatingSystemVersionString
        let nowStr = headerFormatter.string(from: Date())
        let flags = "antiRead=\(prefBool("vkst_anti_read_enabled") ? 1 : 0) antiTyping=\(prefBool("vkst_anti_typing_enabled") ? 1 : 0) adBlock=\(prefBool("vkst_ad_block_enabled") ? 1 : 0) hideRecs=\(prefBool("vkst_hide_recs_enabled") ? 1 : 0) cleanMenu=\(prefBool("vkst_clean_menu_enabled") ? 1 : 0) telBlock=\(prefBool("vkst_telemetry_block_enabled") ? 1 : 0) stripMeta=\(prefBool("vkst_strip_metadata_enabled") ? 1 : 0) bgPlay=\(prefBool("vkst_bg_playback_enabled") ? 1 : 0)"

        var header = """
        VK Mod by alexl2004 v1.2 — Diagnostic Log
        Time: \(nowStr)
        iOS: \(iosVer)
        VK: \(shortVer) (\(buildVer)) | Bundle: \(bundleId)
        Flags: \(flags)
        Logger: \(enabled ? "ON" : "OFF") | Entries: \(snapshot.count)
        ========================================
        """
        if snapshot.isEmpty {
            header += "\n(Записей пока нет)"
        } else {
            header += "\n" + snapshot.joined(separator: "\n")
        }
        return header
    }
}


private final class BgTaskTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var taskId: UIBackgroundTaskIdentifier = .invalid

    func set(_ newId: UIBackgroundTaskIdentifier) {
        lock.lock()
        taskId = newId
        lock.unlock()
    }

    func take() -> UIBackgroundTaskIdentifier {
        lock.lock()
        let cur = taskId
        taskId = .invalid
        lock.unlock()
        return cur
    }

    var isActive: Bool {
        lock.lock()
        let active = (taskId != .invalid)
        lock.unlock()
        return active
    }
}

@MainActor
final class BackgroundTransferKeeper {
    static let shared = BackgroundTransferKeeper()

    private var activeCount: Int = 0
    private let bgTaskBox = BgTaskTokenBox()
    private var silentPlayer: AVAudioPlayer?
    private var didActivateAudioSession = false
    private var watchdogTask: Task<Void, Never>?

    private static let silentWAVData: Data = {
        let sampleRate: UInt32 = 8000
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataSize: UInt32 = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let byteRate: UInt32 = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)
        let chunkSize: UInt32 = 36 + dataSize

        var wav = Data(capacity: Int(44 + dataSize))
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendU32(chunkSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(numChannels)
        appendU32(sampleRate)
        appendU32(byteRate)
        appendU16(blockAlign)
        appendU16(bitsPerSample)
        wav.append(contentsOf: "data".utf8)
        appendU32(dataSize)
        wav.append(Data(count: Int(dataSize)))
        return wav
    }()

    func begin() {
        activeCount += 1
        VKSTLogger.log("BG", "begin() activeCount=\(activeCount)")
        guard activeCount == 1 else { return }
        startBackgroundTask()
        startSilentAudioSession()
        startWatchdog()
    }

    func end() {
        guard activeCount > 0 else { return }
        activeCount -= 1
        VKSTLogger.log("BG", "end() activeCount=\(activeCount)")
        guard activeCount == 0 else { return }
        stopAll()
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000_000)
            guard !Task.isCancelled else { return }
            self?.activeCount = 0
            self?.stopAll()
        }
    }

    private func stopAll() {
        watchdogTask?.cancel()
        watchdogTask = nil
        stopSilentAudioSession()
        endBackgroundTask()
    }

    private func startBackgroundTask() {
        guard !bgTaskBox.isActive else { return }
        let box = bgTaskBox
        let startedId = UIApplication.shared.beginBackgroundTask(withName: "vkst_music_transfer") {
            let expiredId = box.take()
            if expiredId != .invalid {
                UIApplication.shared.endBackgroundTask(expiredId)
            }
            VKSTLogger.log("BG", "beginBackgroundTask expired by iOS")
        }
        bgTaskBox.set(startedId)
        VKSTLogger.log("BG", "bgTask started id=\(startedId.rawValue)")
    }

    private func endBackgroundTask() {
        let id = bgTaskBox.take()
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        VKSTLogger.log("BG", "bgTask ended id=\(id.rawValue)")
    }

    private func startSilentAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback && session.category != .playAndRecord && session.category != .record {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                didActivateAudioSession = true
            }
            let player = try AVAudioPlayer(data: Self.silentWAVData)
            player.numberOfLoops = -1
            player.volume = 0.0
            player.prepareToPlay()
            let ok = player.play()
            silentPlayer = player
            VKSTLogger.log("BG", "silentAudio started play=\(ok)")
        } catch {
            silentPlayer = nil
            VKSTLogger.log("BG", "silentAudio error: \(error.localizedDescription)")
        }
    }

    private func stopSilentAudioSession() {
        silentPlayer?.stop()
        silentPlayer = nil
        if didActivateAudioSession {
            didActivateAudioSession = false
            let session = AVAudioSession.sharedInstance()
            if !session.isOtherAudioPlaying {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}

@MainActor
@objc(VKSTMusicDownloader)
public final class VKSTMusicDownloader: NSObject {
    private static let downloader = MusicDownloadManager()

    @objc public static func syncFolderFromDefaults() {
        if let bookmark = UserDefaults.standard.data(forKey: "vkm_music_folder_bookmark") {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                downloader.setDownloadFolder(url: url)
                return
            }
        }
        downloader.resetToDefaultFolder()
    }

    @objc public static func beginBackgroundTransfer() {
        BackgroundTransferKeeper.shared.begin()
    }

    @objc public static func endBackgroundTransfer() {
        BackgroundTransferKeeper.shared.end()
    }

    @objc public static func isDownloadingAlbumKey(_ albumKey: String) -> Bool {
        downloader.activeBatchAlbumKey == albumKey
    }

    @objc public static func isAlbumCompletedKey(_ albumKey: String) -> Bool {
        downloader.completedAlbumKeys.contains(albumKey)
    }

    @objc public static func activeAlbumCompletedCount() -> Int {
        downloader.activeBatchCompleted
    }

    @objc public static func activeAlbumTotalCount() -> Int {
        downloader.activeBatchTotal
    }

    @objc public static func downloadedCount(forAlbumTitle albumTitle: String) -> Int {
        downloader.downloadedAudioCount(forAlbumTitle: albumTitle)
    }

    @objc public static func activeDownloadCount() -> Int {
        downloader.activeDownloadCount
    }

    @objc public static func failedDownloadCount() -> Int {
        downloader.downloads.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
    }

    @objc public static func downloadItems() -> [[String: Any]] {
        downloader.downloads.map { item in
            var dict: [String: Any] = [
                "id": item.id.uuidString,
                "displayName": item.displayName,
                "subtitle": item.subtitle ?? "",
                "canRetry": (item.track != nil)
            ]
            switch item.status {
            case .downloading(let progress):
                dict["state"] = "downloading"
                dict["progress"] = progress
            case .converting:
                dict["state"] = "converting"
                dict["progress"] = 0.98
            case .completed:
                dict["state"] = "completed"
                dict["progress"] = 1.0
            case .cancelled:
                dict["state"] = "cancelled"
                dict["progress"] = 0.0
            case .failed(let message):
                dict["state"] = "failed"
                dict["error"] = message
                dict["progress"] = 0.0
            }
            return dict
        }
    }

    @objc(retryDownloadWithId:userAgent:)
    public static func retryDownload(id itemId: String, userAgent: String?) {
        guard let uuid = UUID(uuidString: itemId) else { return }
        downloader.retryDownload(id: uuid, userAgent: userAgent)
    }

    @objc(retryAllFailedWithUserAgent:)
    public static func retryAllFailed(userAgent: String?) {
        downloader.retryAllFailedDownloads(userAgent: userAgent)
    }

    @objc(cancelDownloadWithId:)
    public static func cancelDownload(id itemId: String) {
        guard let uuid = UUID(uuidString: itemId) else { return }
        downloader.cancelDownload(id: uuid)
    }

    @objc public static func clearFinishedDownloads() {
        downloader.clearFinishedDownloads()
    }

    @objc public static func cancelAllDownloads() {
        downloader.cancelAllDownloads()
    }

    @objc(downloadTrackWithTitle:artist:album:coverURL:streamURL:userAgent:)
    public static func downloadTrack(
        title: String,
        artist: String,
        album: String?,
        coverURL: String?,
        streamURL: String,
        userAgent: String?
    ) {
        guard let url = URL(string: streamURL) else { return }
        let cov = coverURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let meta = MusicTrackMetadata(
            title: title,
            artist: artist,
            album: album,
            albumArtist: artist,
            year: nil,
            genre: nil,
            coverURL: cov,
            trackNumber: nil,
            totalTracks: nil,
            streamURL: url,
            durationText: nil
        )
        downloader.download(track: meta, subfolderName: album, overwriteExisting: false, userAgent: userAgent)
    }

    @objc(downloadAlbumWithKey:title:artist:coverURL:tracks:resolvedURLs:userAgent:)
    public static func downloadAlbum(
        key: String,
        title: String,
        artist: String,
        coverURL: String?,
        tracks: [[String: Any]],
        resolvedURLs: [String: String],
        userAgent: String?
    ) {
        let cov = coverURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }
        var items: [AlbumTrackItem] = []
        for (idx, dict) in tracks.enumerated() {
            guard let fullId = dict["fullId"] as? String, !fullId.isEmpty else { continue }
            let tTitle = (dict["title"] as? String) ?? "Трек \(idx + 1)"
            let tArtist = (dict["artist"] as? String) ?? artist
            let tCov = (dict["coverURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? cov
            items.append(
                AlbumTrackItem(
                    fullId: fullId,
                    title: tTitle,
                    artist: tArtist,
                    album: title,
                    coverURL: tCov,
                    trackNumber: idx + 1,
                    directURL: nil
                )
            )
        }
        guard !items.isEmpty else { return }
        let albumMeta = MusicAlbumMetadata(
            title: title,
            artist: artist,
            year: nil,
            genre: nil,
            coverURL: cov,
            tracks: items
        )
        downloader.downloadAlbum(
            albumMeta,
            albumKey: key,
            resolvedURLs: resolvedURLs,
            tracksToDownload: nil,
            overwriteExisting: false,
            userAgent: userAgent
        )
    }
}
