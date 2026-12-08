import AVFoundation
import CommonCrypto
import Foundation
import UIKit
import UniformTypeIdentifiers
import WebKit

struct MusicTrackMetadata: Equatable {
    let title: String
    let artist: String
    let album: String?
    let albumArtist: String?
    let year: String?
    let genre: String?
    let coverURL: URL?
    let trackNumber: Int?
    let totalTracks: Int?
    let streamURL: URL
    let durationText: String?

    var displayTitle: String {
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanArtist.isEmpty && !cleanTitle.isEmpty {
            return "\(cleanArtist) — \(cleanTitle)"
        }
        return cleanTitle.isEmpty ? (cleanArtist.isEmpty ? "Аудиозапись VK" : cleanArtist) : cleanTitle
    }
}

struct AlbumTrackItem: Identifiable, Equatable {
    var id: String { fullId }
    let fullId: String
    let title: String
    let artist: String
    let album: String
    let coverURL: URL?
    let trackNumber: Int
    let directURL: URL?

    var expectedFileBaseName: String {
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePart = (!cleanArtist.isEmpty && !cleanTitle.isEmpty) ? "\(cleanArtist) — \(cleanTitle)" : (cleanTitle.isEmpty ? cleanArtist : cleanTitle)
        let raw = String(format: "%02d - %@", trackNumber, titlePart.isEmpty ? "Трек \(trackNumber)" : titlePart)
        return FilenameSanitizer.makeSafeFilename(raw)
    }
}

struct MusicAlbumMetadata: Equatable {
    let title: String
    let artist: String
    let year: String?
    let genre: String?
    let coverURL: URL?
    let tracks: [AlbumTrackItem]
}


struct MusicDownloadItem: Identifiable, Equatable {
    enum Status: Equatable {
        case downloading(Double)
        case converting
        case completed(URL)
        case cancelled
        case failed(String)

        var isActive: Bool {
            switch self {
            case .downloading, .converting: return true
            case .completed, .cancelled, .failed: return false
            }
        }
    }

    let id = UUID()
    let displayName: String
    let subtitle: String?
    let track: MusicTrackMetadata?
    let subfolderName: String?
    let startedAt: Date
    var status: Status
}

enum M3U8PlaylistParser {
    struct KeyInfo: Equatable {
        let method: String
        let keyURL: URL?
        let iv: Data?
    }

    struct Segment: Equatable {
        let url: URL
        let sequenceNumber: Int
        let key: KeyInfo?
    }

    enum ParsedPlaylist: Equatable {
        case master(variantURL: URL)
        case media(segments: [Segment])
    }

    private static let bandwidthRegex = try? NSRegularExpression(pattern: #"BANDWIDTH=(\d+)"#)

    static func parse(_ content: String, baseURL: URL) -> ParsedPlaylist {
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var bestVariantURL: URL?
        var bestBandwidth = -1
        for (index, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") {
            let nextIndex = index + 1
            if nextIndex < lines.count, !lines[nextIndex].hasPrefix("#"),
               let variant = URL(string: lines[nextIndex], relativeTo: baseURL)?.absoluteURL {
                var bw = 0
                if let rx = bandwidthRegex,
                   let match = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                   let bwRange = Range(match.range(at: 1), in: line) {
                    bw = Int(line[bwRange]) ?? 0
                }
                if bestVariantURL == nil || bw > bestBandwidth {
                    bestBandwidth = bw
                    bestVariantURL = variant
                }
            }
        }
        if let bestVariantURL {
            return .master(variantURL: bestVariantURL)
        }

        var mediaSequence = 0
        var activeKey: KeyInfo?
        var segments: [Segment] = []

        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                let raw = line.replacingOccurrences(of: "#EXT-X-MEDIA-SEQUENCE:", with: "")
                mediaSequence = Int(raw) ?? 0
            } else if line.hasPrefix("#EXT-X-KEY:") {
                activeKey = parseKeyTag(line, baseURL: baseURL)
            } else if !line.hasPrefix("#") {
                if let segmentURL = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    let seq = mediaSequence + segments.count
                    segments.append(Segment(url: segmentURL, sequenceNumber: seq, key: activeKey))
                }
            }
        }

        return .media(segments: segments)
    }

    private static let methodAttrRegex = try? NSRegularExpression(pattern: #"METHOD=("([^"]*)"|([^,]*))"#)
    private static let uriAttrRegex = try? NSRegularExpression(pattern: #"URI=("([^"]*)"|([^,]*))"#)
    private static let ivAttrRegex = try? NSRegularExpression(pattern: #"IV=("([^"]*)"|([^,]*))"#)

    private static func parseKeyTag(_ line: String, baseURL: URL) -> KeyInfo {
        let method = extractAttribute(using: methodAttrRegex, from: line) ?? "NONE"
        let uriString = extractAttribute(using: uriAttrRegex, from: line)
        let keyURL = uriString.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL }
        let ivHex = extractAttribute(using: ivAttrRegex, from: line)
        let ivData = ivHex.flatMap(parseHexData)
        return KeyInfo(method: method.uppercased(), keyURL: keyURL, iv: ivData)
    }

    private static func extractAttribute(using regex: NSRegularExpression?, from line: String) -> String? {
        guard let regex,
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
            return nil
        }
        if let quotedRange = Range(match.range(at: 2), in: line) {
            return String(line[quotedRange])
        }
        if let rawRange = Range(match.range(at: 3), in: line) {
            return String(line[rawRange])
        }
        return nil
    }

    static func parseHexData(_ hex: String) -> Data? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("0x") || cleaned.hasPrefix("0X") {
            cleaned = String(cleaned.dropFirst(2))
        }
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var data = Data(capacity: cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<nextIndex], radix: 16) else { return nil }
            data.append(byte)
            index = nextIndex
        }
        return data
    }
}

enum AES128Decryptor {
    static func decryptCBC(data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else {
            return nil
        }
        let outLength = data.count + kCCBlockSizeAES128
        var outData = Data(count: outLength)
        var numBytesDecrypted: size_t = 0

        let status = outData.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            kCCKeySizeAES128,
                            ivBytes.baseAddress,
                            inBytes.baseAddress,
                            data.count,
                            outBytes.baseAddress,
                            outLength,
                            &numBytesDecrypted
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else { return nil }
        outData.removeSubrange(numBytesDecrypted..<outData.count)
        return outData
    }

    static func sequenceIV(for sequenceNumber: Int) -> Data {
        var bigEndian = UInt64(max(0, sequenceNumber)).bigEndian
        var data = Data(count: 8)
        withUnsafeBytes(of: &bigEndian) { bytes in
            data.append(contentsOf: bytes)
        }
        return data
    }
}

enum MPEGTSToAudioDemuxer {
    static func extractAudioPayload(from tsData: Data) -> Data {
        let packetSize = 188
        guard tsData.count >= packetSize else { return Data() }

        var offset = 0
        while offset + packetSize <= tsData.count && tsData[offset] != 0x47 {
            offset += 1
        }

        var output = Data()
        var audioPID: UInt16?

        while offset + packetSize <= tsData.count {
            guard tsData[offset] == 0x47 else {
                offset += 1
                continue
            }

            let b1 = tsData[offset + 1]
            let b2 = tsData[offset + 2]
            let b3 = tsData[offset + 3]

            let payloadUnitStart = (b1 & 0x40) != 0
            let pid = UInt16(b1 & 0x1F) << 8 | UInt16(b2)
            let adaptationControl = (b3 >> 4) & 0x03

            var payloadOffset = offset + 4
            if adaptationControl == 2 {

                offset += packetSize
                continue
            } else if adaptationControl == 3 {
                guard payloadOffset < offset + packetSize else {
                    offset += packetSize
                    continue
                }
                let adaptationLen = Int(tsData[payloadOffset])
                payloadOffset += 1 + adaptationLen
            }

            let packetEnd = offset + packetSize
            guard (adaptationControl & 0x01) != 0, payloadOffset < packetEnd else {
                offset += packetSize
                continue
            }

            if payloadUnitStart && payloadOffset + 9 <= packetEnd {

                if tsData[payloadOffset] == 0x00,
                   tsData[payloadOffset + 1] == 0x00,
                   tsData[payloadOffset + 2] == 0x01 {
                    let streamId = tsData[payloadOffset + 3]
                    if (streamId & 0xE0) == 0xC0 {
                        audioPID = pid
                        let pesHeaderDataLen = Int(tsData[payloadOffset + 8])
                        let esOffset = payloadOffset + 9 + pesHeaderDataLen
                        if esOffset < packetEnd {
                            output.append(tsData[esOffset..<packetEnd])
                        }
                    }
                }
            } else if let knownAudioPID = audioPID, pid == knownAudioPID {
                output.append(tsData[payloadOffset..<packetEnd])
            }

            offset += packetSize
        }

        return output
    }
}

enum FilenameSanitizer {
    private static let cleanAlbumRegexes: [NSRegularExpression] = [
        #"\s+слушать\s+онлайн.*$"#,
        #"\s*[|—–-]\s*(Музыка\s+)?ВКонтакте.*$"#,
        #"\s*·\s*ВКонтакте.*$"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let invalidCharacters = CharacterSet(charactersIn: "/\\?%*|\"<>:").union(.controlCharacters)

    static func cleanAlbumTitle(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for regex in cleanAlbumRegexes {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Альбом VK" : cleaned
    }

    static func makeSafeFilename(_ raw: String, fallback: String = "vk_track") -> String {
        var cleaned = raw.components(separatedBy: invalidCharacters).joined(separator: "_")
        cleaned = cleaned.replacingOccurrences(of: "..", with: "_")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return fallback }
        return clampUTF8(cleaned, maxBytes: 220, fallback: fallback)
    }

    private static func clampUTF8(_ str: String, maxBytes: Int, fallback: String) -> String {
        if str.utf8.count <= maxBytes { return str }
        var bytes = 0
        var endIdx = str.startIndex
        for idx in str.indices {
            let charLen = String(str[idx]).utf8.count
            if bytes + charLen > maxBytes { break }
            bytes += charLen
            endIdx = str.index(after: idx)
        }
        let result = String(str[..<endIdx]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return result.isEmpty ? fallback : result
    }
}

@MainActor
final class MusicDownloadManager {
    private enum Keys {
        static let folderBookmark = "vkm_music_folder_bookmark"
        static let folderName = "vkm_music_folder_name"
        static let saveAsMP3 = "vkm_music_save_as_mp3"
    }

    var downloads: [MusicDownloadItem] = []
    var selectedFolderName: String
    var activeBatchAlbumTitle: String?
    var activeBatchAlbumKey: String?
    var activeBatchTotal: Int = 0
    var activeBatchCompleted: Int = 0
    var completedAlbumKeys: Set<String> = []
    var saveAsMP3: Bool {
        didSet { UserDefaults.standard.set(saveAsMP3, forKey: Keys.saveAsMP3) }
    }

    var hasCustomFolder: Bool { folderBookmarkData != nil }
    var activeDownloadCount: Int { downloads.filter(\.status.isActive).count }

    private var folderBookmarkData: Data?
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var lastNotifiedProgress: [UUID: Double] = [:]
    private var activeAlbumTask: Task<Void, Never>?
    private var activeRetryTask: Task<Void, Never>?
    private var activeStandaloneTasks: [UUID: Task<Void, Never>] = [:]
    private var activeStandaloneCount: Int = 0
    private var standaloneWaiters: [CheckedContinuation<Void, Never>] = []
    private var activeAlbumToken: UUID?
    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    init() {
        self.folderBookmarkData = UserDefaults.standard.data(forKey: Keys.folderBookmark)
        self.selectedFolderName = UserDefaults.standard.string(forKey: Keys.folderName) ?? "Файлы → VK → VK Music"
        self.saveAsMP3 = UserDefaults.standard.object(forKey: Keys.saveAsMP3) as? Bool ?? true
    }

    private func postProgressAndLibraryChanged() {
        NotificationCenter.default.post(name: Notification.Name("VKSTMusicDownloadProgressNotification"), object: nil)
        NotificationCenter.default.post(name: Notification.Name("VKSTMusicLibraryDidChangeNotification"), object: nil)
    }

    func downloadedAudioCount(forAlbumTitle title: String) -> Int {
        let cleanTitle = FilenameSanitizer.cleanAlbumTitle(title)
        let folderName = FilenameSanitizer.makeSafeFilename(cleanTitle, fallback: "VK Album")
        let audioExts: Set<String> = ["mp3", "m4a", "aac"]
        return withResolvedRootFolder { rootFolder in
            let albumDir = rootFolder.appendingPathComponent(folderName, isDirectory: true)
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: albumDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return 0 }
            return children.filter { audioExts.contains($0.pathExtension.lowercased()) }.count
        }
    }


    func setDownloadFolder(url: URL) {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let bookmark = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            folderBookmarkData = bookmark
            selectedFolderName = url.lastPathComponent.isEmpty ? "Выбранная папка" : url.lastPathComponent
            UserDefaults.standard.set(bookmark, forKey: Keys.folderBookmark)
            UserDefaults.standard.set(selectedFolderName, forKey: Keys.folderName)
        } catch {

        }
    }

    func resetToDefaultFolder() {
        folderBookmarkData = nil
        selectedFolderName = "Файлы → VK → VK Music"
        UserDefaults.standard.removeObject(forKey: Keys.folderBookmark)
        UserDefaults.standard.removeObject(forKey: Keys.folderName)
    }

    func clearFinishedDownloads() {
        let removedIds = Set(downloads.filter { !$0.status.isActive }.map(\.id))
        downloads.removeAll { !$0.status.isActive }
        for id in removedIds { lastNotifiedProgress.removeValue(forKey: id) }
        postProgressAndLibraryChanged()
    }

    func removeDownload(id: UUID) {
        cancelDownload(id: id)
        downloads.removeAll { $0.id == id }
        lastNotifiedProgress.removeValue(forKey: id)
        postProgressAndLibraryChanged()
    }

    func cancelDownload(id: UUID) {
        activeStandaloneTasks[id]?.cancel()
        activeStandaloneTasks.removeValue(forKey: id)
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        lastNotifiedProgress.removeValue(forKey: id)
        if let idx = downloads.firstIndex(where: { $0.id == id }), downloads[idx].status.isActive {
            downloads[idx].status = .cancelled
        }
        postProgressAndLibraryChanged()
    }

    func cancelAllDownloads() {
        activeAlbumTask?.cancel()
        activeAlbumTask = nil
        activeRetryTask?.cancel()
        activeRetryTask = nil
        activeAlbumToken = nil
        activeBatchAlbumTitle = nil
        activeBatchAlbumKey = nil
        activeBatchTotal = 0
        activeBatchCompleted = 0
        for (_, task) in activeStandaloneTasks {
            task.cancel()
        }
        activeStandaloneTasks.removeAll()
        for (_, task) in activeTasks {
            task.cancel()
        }
        activeTasks.removeAll()
        lastNotifiedProgress.removeAll()
        let waiters = standaloneWaiters
        standaloneWaiters.removeAll()
        for w in waiters { w.resume() }
        for idx in downloads.indices where downloads[idx].status.isActive {
            downloads[idx].status = .cancelled
        }
        postProgressAndLibraryChanged()
    }

    private func acquireStandaloneSlot() async {
        while activeStandaloneCount >= 3 && !Task.isCancelled {
            await withCheckedContinuation { continuation in
                standaloneWaiters.append(continuation)
            }
        }
        if !Task.isCancelled {
            activeStandaloneCount += 1
        }
    }

    private func releaseStandaloneSlot() {
        if activeStandaloneCount > 0 {
            activeStandaloneCount -= 1
        }
        if !standaloneWaiters.isEmpty {
            let next = standaloneWaiters.removeFirst()
            next.resume()
        }
    }

    func retryDownload(id: UUID, userAgent: String?) {
        guard let existing = downloads.first(where: { $0.id == id }),
              let track = existing.track else { return }
        downloads.removeAll { $0.id == id }
        lastNotifiedProgress.removeValue(forKey: id)
        postProgressAndLibraryChanged()
        download(track: track, subfolderName: existing.subfolderName, userAgent: userAgent)
    }

    func retryAllFailedDownloads(userAgent: String?) {
        let retryable = downloads.filter { item in
            guard item.track != nil else { return false }
            switch item.status {
            case .failed, .cancelled: return true
            default: return false
            }
        }
        guard !retryable.isEmpty else { return }
        let ids = Set(retryable.map(\.id))
        downloads.removeAll { ids.contains($0.id) }
        for id in ids { lastNotifiedProgress.removeValue(forKey: id) }
        postProgressAndLibraryChanged()
        activeRetryTask?.cancel()
        activeRetryTask = Task {
            for item in retryable {
                guard !Task.isCancelled else { break }
                guard let track = item.track else { continue }
                _ = await startTrackedDownload(
                    track: track,
                    subfolderName: item.subfolderName,
                    prefetchedArtwork: nil,
                    overwriteExisting: false,
                    userAgent: userAgent
                )
                postProgressAndLibraryChanged()
            }
            if !Task.isCancelled {
                activeRetryTask = nil
            }
        }
    }

    func existingTrackIds(in album: MusicAlbumMetadata) -> Set<String> {
        let cleanTitle = FilenameSanitizer.cleanAlbumTitle(album.title)
        let folderName = FilenameSanitizer.makeSafeFilename(cleanTitle, fallback: "VK Album")
        let audioExts = ["m4a", "mp3", "aac"]

        return withResolvedRootFolder { rootFolder in
            let albumDir = rootFolder.appendingPathComponent(folderName, isDirectory: true)
            guard FileManager.default.fileExists(atPath: albumDir.path) else {
                return []
            }
            var found: Set<String> = []
            for track in album.tracks {
                let base = track.expectedFileBaseName
                let exists = audioExts.contains { ext in
                    FileManager.default.fileExists(atPath: albumDir.appendingPathComponent("\(base).\(ext)").path)
                }
                if exists {
                    found.insert(track.fullId)
                }
            }
            return found
        }
    }

    func downloadAlbum(
        _ album: MusicAlbumMetadata,
        albumKey: String = "",
        resolvedURLs: [String: String],
        tracksToDownload: [AlbumTrackItem]? = nil,
        overwriteExisting: Bool = false,
        userAgent: String?
    ) {
        let cleanTitle = FilenameSanitizer.cleanAlbumTitle(album.title)
        let folderName = FilenameSanitizer.makeSafeFilename(cleanTitle, fallback: "VK Album")
        let key = albumKey.isEmpty ? cleanTitle : albumKey
        let total = album.tracks.count
        let targetTracks = tracksToDownload ?? album.tracks
        let existingIds = overwriteExisting ? Set<String>() : existingTrackIds(in: album)
        VKSTLogger.log("DOWNLOAD", "album start '\(cleanTitle)' tracks=\(targetTracks.count) existing=\(existingIds.count) resolvedURLs=\(resolvedURLs.count)")

        activeAlbumTask?.cancel()
        let token = UUID()
        activeAlbumToken = token
        completedAlbumKeys.remove(key)
        activeBatchAlbumTitle = cleanTitle
        activeBatchAlbumKey = key
        activeBatchTotal = targetTracks.count
        activeBatchCompleted = 0
        postProgressAndLibraryChanged()

        activeAlbumTask = Task {
            BackgroundTransferKeeper.shared.begin()
            var failedCount = 0
            defer {
                VKSTLogger.log("DOWNLOAD", "album finish '\(cleanTitle)' completed=\(activeBatchCompleted)/\(targetTracks.count) failed=\(failedCount) cancelled=\(Task.isCancelled)")
                if activeAlbumToken == token {
                    if !Task.isCancelled && failedCount == 0 && activeBatchCompleted >= targetTracks.count && targetTracks.count > 0 {
                        completedAlbumKeys.insert(key)
                    }
                    if activeBatchAlbumKey == key {
                        activeBatchAlbumTitle = nil
                        activeBatchAlbumKey = nil
                        activeBatchTotal = 0
                        activeBatchCompleted = 0
                    }
                    activeAlbumTask = nil
                    activeAlbumToken = nil
                }
                BackgroundTransferKeeper.shared.end()
                postProgressAndLibraryChanged()
            }
            var artworkByURL: [URL: Data] = [:]
            var albumCoverData: Data?
            if let coverURL = album.coverURL {
                if let data = await fetchArtworkData(from: coverURL, userAgent: userAgent) {
                    let normalized = Self.normalizeArtworkJPEG(data)
                    artworkByURL[coverURL] = normalized
                    albumCoverData = normalized
                    saveAlbumCoverImage(data, intoSubfolder: folderName, overwrite: overwriteExisting)
                }
            }

            for trackItem in targetTracks {
                guard !Task.isCancelled else { break }
                if !overwriteExisting && existingIds.contains(trackItem.fullId) {
                    activeBatchCompleted += 1
                    postProgressAndLibraryChanged()
                    continue
                }
                let baseKey = trackItem.fullId.split(separator: "_").prefix(2).joined(separator: "_")
                let urlString = resolvedURLs[trackItem.fullId] ?? resolvedURLs[baseKey] ?? trackItem.directURL?.absoluteString
                guard let urlString, let streamURL = URL(string: urlString), Self.isValidHTTPSURL(streamURL) else {
                    failedCount += 1
                    VKSTLogger.log("DOWNLOAD", "missing URL for #\(trackItem.trackNumber) '\(trackItem.title)' id=\(trackItem.fullId)")
                    let failed = MusicDownloadItem(
                        displayName: "\(String(format: "%02d", trackItem.trackNumber)) — \(trackItem.title)",
                        subtitle: cleanTitle,
                        track: nil,
                        subfolderName: folderName,
                        startedAt: Date(),
                        status: .failed("Не удалось получить ссылку трека")
                    )
                    downloads.insert(failed, at: 0)
                    postProgressAndLibraryChanged()
                    continue
                }

                let trackArt: Data?
                if let trackCoverURL = trackItem.coverURL {
                    if let cached = artworkByURL[trackCoverURL] {
                        trackArt = cached
                    } else if let fetched = await fetchArtworkData(from: trackCoverURL, userAgent: userAgent) {
                        let normalized = Self.normalizeArtworkJPEG(fetched)
                        artworkByURL[trackCoverURL] = normalized
                        trackArt = normalized
                        if albumCoverData == nil {
                            albumCoverData = normalized
                            saveAlbumCoverImage(fetched, intoSubfolder: folderName, overwrite: overwriteExisting)
                        }
                    } else {
                        trackArt = albumCoverData
                    }
                } else {
                    trackArt = albumCoverData
                }

                let metadata = MusicTrackMetadata(
                    title: trackItem.title,
                    artist: trackItem.artist,
                    album: cleanTitle,
                    albumArtist: album.artist.isEmpty ? trackItem.artist : album.artist,
                    year: album.year,
                    genre: album.genre,
                    coverURL: trackItem.coverURL ?? album.coverURL,
                    trackNumber: trackItem.trackNumber,
                    totalTracks: total,
                    streamURL: streamURL,
                    durationText: nil
                )
                let succeeded = await startTrackedDownload(
                    track: metadata,
                    subfolderName: folderName,
                    prefetchedArtwork: trackArt,
                    overwriteExisting: overwriteExisting,
                    userAgent: userAgent
                )
                if succeeded {
                    activeBatchCompleted += 1
                } else if !Task.isCancelled {
                    failedCount += 1
                }
                postProgressAndLibraryChanged()
            }
        }
    }

    func download(track: MusicTrackMetadata, subfolderName: String? = nil, overwriteExisting: Bool = false, userAgent: String?) {
        let prefix = track.trackNumber.map { String(format: "%02d - ", $0) } ?? ""
        let fileDisplayName = prefix + track.displayTitle
        let item = MusicDownloadItem(
            displayName: fileDisplayName,
            subtitle: subfolderName ?? selectedFolderName,
            track: track,
            subfolderName: subfolderName,
            startedAt: Date(),
            status: .downloading(0.01)
        )
        let itemId = item.id
        downloads.insert(item, at: 0)
        lastNotifiedProgress[itemId] = 0.01
        postProgressAndLibraryChanged()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.acquireStandaloneSlot()
            defer {
                self.releaseStandaloneSlot()
                self.activeStandaloneTasks.removeValue(forKey: itemId)
            }
            if Task.isCancelled {
                self.updateStatus(id: itemId, status: .cancelled)
                self.postProgressAndLibraryChanged()
                return
            }
            await self.startTrackedDownload(
                track: track,
                subfolderName: subfolderName,
                prefetchedArtwork: nil,
                overwriteExisting: overwriteExisting,
                userAgent: userAgent,
                existingItemId: itemId
            )
            self.postProgressAndLibraryChanged()
        }
        activeStandaloneTasks[itemId] = task
    }

    @discardableResult
    private func startTrackedDownload(
        track: MusicTrackMetadata,
        subfolderName: String?,
        prefetchedArtwork: Data?,
        overwriteExisting: Bool,
        userAgent: String?,
        existingItemId: UUID? = nil
    ) async -> Bool {
        let prefix = track.trackNumber.map { String(format: "%02d - ", $0) } ?? ""
        let fileDisplayName = prefix + track.displayTitle
        let itemId: UUID
        if let existingItemId {
            itemId = existingItemId
            updateStatus(id: itemId, status: .downloading(0.05))
        } else {
            let item = MusicDownloadItem(
                displayName: fileDisplayName,
                subtitle: subfolderName ?? selectedFolderName,
                track: track,
                subfolderName: subfolderName,
                startedAt: Date(),
                status: .downloading(0.05)
            )
            downloads.insert(item, at: 0)
            itemId = item.id
            lastNotifiedProgress[itemId] = 0.05
        }
        BackgroundTransferKeeper.shared.begin()
        defer { BackgroundTransferKeeper.shared.end() }

        var succeeded = false
        let task = Task {
            succeeded = await performDownload(
                itemId: itemId,
                fileDisplayName: fileDisplayName,
                track: track,
                subfolderName: subfolderName,
                prefetchedArtwork: prefetchedArtwork,
                overwriteExisting: overwriteExisting,
                userAgent: userAgent
            )
            activeTasks.removeValue(forKey: itemId)
        }
        activeTasks[itemId] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return succeeded
    }

    private func performDownload(
        itemId: UUID,
        fileDisplayName: String,
        track: MusicTrackMetadata,
        subfolderName: String?,
        prefetchedArtwork: Data?,
        overwriteExisting: Bool,
        userAgent: String?
    ) async -> Bool {
        guard Self.isValidHTTPSURL(track.streamURL) else {
            updateStatus(id: itemId, status: .failed("Некорректный адрес потока"))
            return false
        }

        let cookies = await fetchCookies(for: track.streamURL)
        if Task.isCancelled {
            updateStatus(id: itemId, status: .cancelled)
            return false
        }

        let artworkData: Data?
        if let prefetchedArtwork {
            artworkData = prefetchedArtwork
        } else if let coverURL = track.coverURL {
            if let fetched = await fetchArtworkData(from: coverURL, userAgent: userAgent) {
                artworkData = Self.normalizeArtworkJPEG(fetched)
            } else {
                artworkData = nil
            }
        } else {
            artworkData = nil
        }

        do {
            try Task.checkCancellation()
            VKSTLogger.log("DOWNLOAD", "track start '\(fileDisplayName)' ext=\(track.streamURL.pathExtension.lowercased())")
            let tempAudioURL = try await downloadAudioToTemp(
                track: track,
                cookies: cookies,
                artworkData: artworkData,
                userAgent: userAgent
            ) { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.activeTasks[itemId] != nil else { return }
                    self.updateStatus(id: itemId, status: .downloading(progress))
                }
            }

            try Task.checkCancellation()
            updateStatus(id: itemId, status: .converting)
            let finalFileURL = try await saveToDestinationFolder(
                tempSourceURL: tempAudioURL,
                subfolderName: subfolderName,
                baseName: FilenameSanitizer.makeSafeFilename(fileDisplayName),
                overwriteExisting: overwriteExisting
            )
            VKSTLogger.log("DOWNLOAD", "track OK '\(finalFileURL.lastPathComponent)'")
            updateStatus(id: itemId, status: .completed(finalFileURL))
            return true
        } catch is CancellationError {
            VKSTLogger.log("DOWNLOAD", "track cancelled '\(fileDisplayName)'")
            updateStatus(id: itemId, status: .cancelled)
            return false
        } catch {
            if Task.isCancelled {
                updateStatus(id: itemId, status: .cancelled)
            } else {
                let nsErr = error as NSError
                VKSTLogger.log("DOWNLOAD", "track FAIL '\(fileDisplayName)': domain=\(nsErr.domain) errCode=\(nsErr.code) \(error.localizedDescription)")
                updateStatus(id: itemId, status: .failed(error.localizedDescription))
            }
            return false
        }
    }

    private func fetchArtworkData(from url: URL, userAgent: String?) async -> Data? {
        guard Self.isValidHTTPSURL(url) else { return nil }
        var req = URLRequest(url: url)
        if let userAgent { req.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        guard let (data, resp) = try? await downloadSession.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return data
    }

    private static func normalizeArtworkJPEG(_ data: Data) -> Data {
        if data.starts(with: [0xFF, 0xD8]) { return data }
        return UIImage(data: data)?.jpegData(compressionQuality: 0.92) ?? data
    }

    private func updateStatus(id: UUID, status: MusicDownloadItem.Status) {
        guard let idx = downloads.firstIndex(where: { $0.id == id }) else { return }
        if case let .downloading(newProg) = status {
            switch downloads[idx].status {
            case .converting, .completed, .cancelled, .failed:
                return
            case .downloading(let curProg):
                let clamped = max(curProg, newProg)
                let last = lastNotifiedProgress[id] ?? 0.0
                let shouldNotify = (clamped - last >= 0.05) || (clamped >= 0.95 && last < 0.95)
                if !shouldNotify {
                    return
                }
                lastNotifiedProgress[id] = clamped
                downloads[idx].status = .downloading(clamped)
                NotificationCenter.default.post(name: Notification.Name("VKSTMusicDownloadProgressNotification"), object: nil)
                return
            }
        } else {
            lastNotifiedProgress.removeValue(forKey: id)
        }
        downloads[idx].status = status
        NotificationCenter.default.post(name: Notification.Name("VKSTMusicDownloadProgressNotification"), object: nil)
    }

    private static let allowedCookieDomains = [
        "vk.com", "vk.ru", "vk.me", "userapi.com",
        "vkuseraudio.net", "vkuseraudio.com", "vk-cdn.net", "vk-cdn.me"
    ]

    private static func isValidHTTPSURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") || host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") {
            return false
        }
        return true
    }

    private static func isTrustedAudioHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        for allowed in allowedCookieDomains {
            if lower == allowed || lower.hasSuffix("." + allowed) { return true }
        }
        return false
    }

    private func fetchCookies(for url: URL) async -> [HTTPCookie] {
        guard let host = url.host?.lowercased(), Self.isTrustedAudioHost(host) else {
            return []
        }
        return await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                let relevant = cookies.filter { cookie in
                    let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    return host == domain || host.hasSuffix("." + domain)
                }
                continuation.resume(returning: relevant)
            }
        }
    }

    private func downloadAudioToTemp(
        track: MusicTrackMetadata,
        cookies: [HTTPCookie],
        artworkData: Data?,
        userAgent: String?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let session = downloadSession
        let url = track.streamURL
        let ext = url.pathExtension.lowercased()
        if ext == "ts" || ext == "m4s" {
            throw NSError(domain: "VKMusic", code: 9, userInfo: [NSLocalizedDescriptionKey: "Перехвачен отдельный сегмент вместо полного плейлиста .m3u8"])
        }

        func makeRequest(for target: URL) -> URLRequest {
            var req = URLRequest(url: target)
            if let userAgent {
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            }
            if let targetHost = target.host?.lowercased(), Self.isTrustedAudioHost(targetHost) {
                req.setValue("https://m.vk.com/", forHTTPHeaderField: "Referer")
                if !cookies.isEmpty {
                    let matching = cookies.filter { cookie in
                        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                        return targetHost == domain || targetHost.hasSuffix("." + domain)
                    }
                    if !matching.isEmpty {
                        let cookieHeader = HTTPCookie.requestHeaderFields(with: matching)
                        for (k, v) in cookieHeader {
                            req.setValue(v, forHTTPHeaderField: k)
                        }
                    }
                }
            }
            return req
        }

        if ext == "mp3" || ext == "m4a" || ext == "aac" {
            let (downloadedTmp, response) = try await session.download(for: makeRequest(for: url))
            defer { try? FileManager.default.removeItem(at: downloadedTmp) }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw NSError(domain: "VKMusic", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось скачать аудиофайл"])
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: downloadedTmp.path)
            let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize > 0 else {
                throw NSError(domain: "VKMusic", code: 1, userInfo: [NSLocalizedDescriptionKey: "Получен пустой аудиофайл"])
            }
            onProgress(0.95)
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            if ext == "mp3" {
                try Self.writeMP3WithID3Tag(to: out, sourceAudioURL: downloadedTmp, track: track, artworkData: artworkData, stripExistingID3: true)
            } else {
                try FileManager.default.moveItem(at: downloadedTmp, to: out)
            }
            return out
        }

        var playlistURL = url
        var (manifestData, manifestResp) = try await session.data(for: makeRequest(for: playlistURL))
        guard let manifestHTTP = manifestResp as? HTTPURLResponse, (200..<300).contains(manifestHTTP.statusCode),
              let manifestText = String(data: manifestData, encoding: .utf8) else {
            throw NSError(domain: "VKMusic", code: 2, userInfo: [NSLocalizedDescriptionKey: "Не удалось загрузить плейлист .m3u8"])
        }

        var parsed = M3U8PlaylistParser.parse(manifestText, baseURL: playlistURL)
        if case let .master(variantURL) = parsed {
            guard Self.isValidHTTPSURL(variantURL) else {
                throw NSError(domain: "VKMusic", code: 3, userInfo: [NSLocalizedDescriptionKey: "Небезопасный адрес варианта .m3u8"])
            }
            playlistURL = variantURL
            (manifestData, manifestResp) = try await session.data(for: makeRequest(for: playlistURL))
            guard let varHTTP = manifestResp as? HTTPURLResponse, (200..<300).contains(varHTTP.statusCode),
                  let variantText = String(data: manifestData, encoding: .utf8) else {
                throw NSError(domain: "VKMusic", code: 3, userInfo: [NSLocalizedDescriptionKey: "Некорректный вариант .m3u8"])
            }
            parsed = M3U8PlaylistParser.parse(variantText, baseURL: playlistURL)
        }

        guard case let .media(segments) = parsed, !segments.isEmpty else {
            throw NSError(domain: "VKMusic", code: 4, userInfo: [NSLocalizedDescriptionKey: "В плейлисте нет аудиосегментов (возможно, DRM)"])
        }

        let fm = FileManager.default
        let streamTmpURL = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).raw")
        fm.createFile(atPath: streamTmpURL.path, contents: nil)
        let writeHandle = try FileHandle(forWritingTo: streamTmpURL)
        var keepStreamTmp = false
        defer {
            try? writeHandle.close()
            if !keepStreamTmp {
                try? fm.removeItem(at: streamTmpURL)
            }
        }

        var keyCache: [URL: Data] = [:]
        var headerSample = Data()
        var totalBytesWritten = 0

        for (index, segment) in segments.enumerated() {
            try Task.checkCancellation()
            guard Self.isValidHTTPSURL(segment.url) else {
                throw NSError(domain: "VKMusic", code: 5, userInfo: [NSLocalizedDescriptionKey: "Некорректный URL сегмента \(index + 1)"])
            }
            var segData = Data()
            var segOK = false
            for attempt in 1...3 {
                try Task.checkCancellation()
                if let (d, r) = try? await session.data(for: makeRequest(for: segment.url)),
                   let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode), !d.isEmpty {
                    segData = d
                    segOK = true
                    break
                }
                if attempt < 3 {
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 300_000_000)
                }
            }
            guard segOK else {
                throw NSError(domain: "VKMusic", code: 5, userInfo: [NSLocalizedDescriptionKey: "Ошибка загрузки сегмента \(index + 1)"])
            }

            if let keyInfo = segment.key, keyInfo.method != "NONE" {
                guard keyInfo.method == "AES-128", let keyURL = keyInfo.keyURL, Self.isValidHTTPSURL(keyURL) else {
                    throw NSError(domain: "VKMusic", code: 6, userInfo: [NSLocalizedDescriptionKey: "Поток защищён неподдерживаемым типом шифрования (\(keyInfo.method))"])
                }
                let keyData: Data
                if let cached = keyCache[keyURL] {
                    keyData = cached
                } else {
                    let (fetchedKey, keyResp) = try await session.data(for: makeRequest(for: keyURL))
                    guard let keyHTTP = keyResp as? HTTPURLResponse, (200..<300).contains(keyHTTP.statusCode),
                          fetchedKey.count == kCCKeySizeAES128 else {
                        throw NSError(domain: "VKMusic", code: 7, userInfo: [NSLocalizedDescriptionKey: "Некорректный ключ расшифровки"])
                    }
                    keyCache[keyURL] = fetchedKey
                    keyData = fetchedKey
                }
                let iv = keyInfo.iv ?? AES128Decryptor.sequenceIV(for: segment.sequenceNumber)
                guard let decrypted = AES128Decryptor.decryptCBC(data: segData, key: keyData, iv: iv) else {
                    throw NSError(domain: "VKMusic", code: 7, userInfo: [NSLocalizedDescriptionKey: "Не удалось расшифровать аудиосегмент"])
                }
                segData = decrypted
            }

            let outChunk: Data
            if segment.url.pathExtension.lowercased() == "ts" || (segData.first == 0x47 && segData.count >= 188) {
                let extracted = MPEGTSToAudioDemuxer.extractAudioPayload(from: segData)
                let rawChunk = extracted.isEmpty ? segData : extracted
                outChunk = Self.stripLeadingID3v2(from: rawChunk)
            } else {
                outChunk = Self.stripLeadingID3v2(from: segData)
            }

            if !outChunk.isEmpty {
                try writeHandle.write(contentsOf: outChunk)
                totalBytesWritten += outChunk.count
                if headerSample.count < 2048 {
                    let need = 2048 - headerSample.count
                    headerSample.append(outChunk.prefix(need))
                }
            }

            let fraction = min(0.98, Double(index + 1) / Double(segments.count))
            onProgress(fraction)
        }

        try writeHandle.close()
        guard totalBytesWritten > 0 else {
            throw NSError(domain: "VKMusic", code: 8, userInfo: [NSLocalizedDescriptionKey: "Получен пустой аудиопоток"])
        }

        let elementaryExt = Self.detectElementaryAudioExtension(from: headerSample)
        let rawAudioURL = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(elementaryExt)")
        try fm.moveItem(at: streamTmpURL, to: rawAudioURL)
        keepStreamTmp = true

        if saveAsMP3 && elementaryExt == "mp3" {
            let mp3URL = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
            defer { try? fm.removeItem(at: rawAudioURL) }
            try Self.writeMP3WithID3Tag(to: mp3URL, sourceAudioURL: rawAudioURL, track: track, artworkData: artworkData)
            return mp3URL
        }

        let m4aURL = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: rawAudioURL)
        if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
            exporter.metadata = Self.buildMetadataItems(for: track, artworkData: artworkData)
            var exportOK = false
            if #available(iOS 18.0, *) {
                if (try? await exporter.export(to: m4aURL, as: .m4a)) != nil {
                    exportOK = true
                }
            } else {
                exporter.outputURL = m4aURL
                exporter.outputFileType = .m4a
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    exporter.exportAsynchronously {
                        continuation.resume()
                    }
                }
                exportOK = (exporter.status == .completed)
            }
            if exportOK && fm.fileExists(atPath: m4aURL.path) {
                try? fm.removeItem(at: rawAudioURL)
                return m4aURL
            }
            try? fm.removeItem(at: m4aURL)
        }

        return rawAudioURL
    }

    private static func writeMP3WithID3Tag(to url: URL, sourceAudioURL: URL, track: MusicTrackMetadata, artworkData: Data?, stripExistingID3: Bool = false) throws {
        let tag = ID3v2TagBuilder.buildTag(for: track, artworkData: artworkData)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let writeHandle = try FileHandle(forWritingTo: url)
        let readHandle = try FileHandle(forReadingFrom: sourceAudioURL)
        defer {
            try? writeHandle.close()
            try? readHandle.close()
        }
        if stripExistingID3 {
            if let hdr = try readHandle.read(upToCount: 10), hdr.count == 10,
               hdr[0] == 0x49, hdr[1] == 0x44, hdr[2] == 0x33 {
                let b6 = Int(hdr[6] & 0x7F)
                let b7 = Int(hdr[7] & 0x7F)
                let b8 = Int(hdr[8] & 0x7F)
                let b9 = Int(hdr[9] & 0x7F)
                let skipBytes = UInt64(10 + ((b6 << 21) | (b7 << 14) | (b8 << 7) | b9))
                try readHandle.seek(toOffset: skipBytes)
            } else {
                try readHandle.seek(toOffset: 0)
            }
        }
        if !tag.isEmpty {
            try writeHandle.write(contentsOf: tag)
        }
        while true {
            let chunk = try readHandle.read(upToCount: 262144) ?? Data()
            if chunk.isEmpty { break }
            try writeHandle.write(contentsOf: chunk)
        }
    }

    private static func stripLeadingID3v2(from data: Data) -> Data {
        guard data.count >= 10,
              data[data.startIndex] == 0x49,
              data[data.startIndex + 1] == 0x44,
              data[data.startIndex + 2] == 0x33 else {
            return data
        }
        let b6 = Int(data[data.startIndex + 6] & 0x7F)
        let b7 = Int(data[data.startIndex + 7] & 0x7F)
        let b8 = Int(data[data.startIndex + 8] & 0x7F)
        let b9 = Int(data[data.startIndex + 9] & 0x7F)
        let tagSize = (b6 << 21) | (b7 << 14) | (b8 << 7) | b9
        let totalHeader = 10 + tagSize
        guard totalHeader < data.count else { return data }
        return data.subdata(in: (data.startIndex + totalHeader)..<data.endIndex)
    }

    private static func detectElementaryAudioExtension(from data: Data) -> String {
        let limit = min(data.count - 1, 2048)
        guard limit > 0 else { return "aac" }
        for i in 0..<limit {
            let b0 = data[data.startIndex + i]
            let b1 = data[data.startIndex + i + 1]
            if b0 == 0xFF && (b1 & 0xF6) == 0xF0 {
                return "aac"
            }
            if b0 == 0xFF && (b1 & 0xE0) == 0xE0 {
                let layerBits = (b1 >> 1) & 0x03
                if layerBits == 0x01 {
                    return "mp3"
                }
                if layerBits == 0x00 {
                    return "aac"
                }
            }
        }
        return "mp3"
    }

    private static func buildMetadataItems(for track: MusicTrackMetadata, artworkData: Data?) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        func addString(_ id: AVMetadataIdentifier, _ value: String?) {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return }
            let item = AVMutableMetadataItem()
            item.identifier = id
            item.value = trimmed as NSString
            item.extendedLanguageTag = "und"
            items.append(item)
        }

        addString(.commonIdentifierTitle, track.title)
        addString(.commonIdentifierArtist, track.artist)
        addString(.commonIdentifierAlbumName, track.album)
        addString(.iTunesMetadataAlbumArtist, track.albumArtist)
        addString(.commonIdentifierCreationDate, track.year)
        addString(.iTunesMetadataUserGenre, track.genre)

        if let num = track.trackNumber {
            let total = track.totalTracks ?? 0
            var bytes = [UInt8](repeating: 0, count: 8)
            bytes[2] = UInt8((num >> 8) & 0xFF)
            bytes[3] = UInt8(num & 0xFF)
            bytes[4] = UInt8((total >> 8) & 0xFF)
            bytes[5] = UInt8(total & 0xFF)
            let trackItem = AVMutableMetadataItem()
            trackItem.identifier = .iTunesMetadataTrackNumber
            trackItem.value = Data(bytes) as NSData
            trackItem.dataType = kCMMetadataBaseDataType_RawData as String
            items.append(trackItem)
        }

        if let artworkData, !artworkData.isEmpty {
            let isPNG = artworkData.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let isJPEG = artworkData.starts(with: [0xFF, 0xD8])
            let normalized = (isPNG || isJPEG) ? artworkData : (UIImage(data: artworkData)?.jpegData(compressionQuality: 0.92) ?? artworkData)
            let artItem = AVMutableMetadataItem()
            artItem.identifier = .commonIdentifierArtwork
            artItem.value = normalized as NSData
            let outPNG = normalized.starts(with: [0x89, 0x50, 0x4E, 0x47])
            artItem.dataType = (outPNG ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
            items.append(artItem)
        }

        return items
    }

    private func withResolvedRootFolder<T>(_ body: (URL) throws -> T) rethrows -> T {
        var resolvedExternalURL: URL?
        if let bookmark = folderBookmarkData {
            var isStale = false
            if let folderURL = try? URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                resolvedExternalURL = folderURL
                if isStale { setDownloadFolder(url: folderURL) }
            }
        }

        let rootFolder: URL
        var isAccessingExternal = false
        if let resolvedExternalURL {
            isAccessingExternal = resolvedExternalURL.startAccessingSecurityScopedResource()
            rootFolder = resolvedExternalURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let defaultMusic = docs.appendingPathComponent("VK Music", isDirectory: true)
            try? FileManager.default.createDirectory(at: defaultMusic, withIntermediateDirectories: true)
            rootFolder = defaultMusic
        }

        defer {
            if isAccessingExternal {
                resolvedExternalURL?.stopAccessingSecurityScopedResource()
            }
        }
        return try body(rootFolder)
    }


    private func saveAlbumCoverImage(_ data: Data, intoSubfolder subfolderName: String, overwrite: Bool) {
        guard !data.isEmpty else { return }
        let isOriginalJPEG = data.starts(with: [0xFF, 0xD8])
        let isOriginalPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let finalData = (isOriginalJPEG || isOriginalPNG) ? data : (UIImage(data: data)?.jpegData(compressionQuality: 0.95) ?? data)
        let isPNG = finalData.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let coverFilename = isPNG ? "cover.png" : "cover.jpg"
        withResolvedRootFolder { rootFolder in
            let safeFolder = FilenameSanitizer.makeSafeFilename(subfolderName, fallback: "Album")
            let sub = rootFolder.appendingPathComponent(safeFolder, isDirectory: true)
            try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let dest = sub.appendingPathComponent(coverFilename)
            if overwrite || !FileManager.default.fileExists(atPath: dest.path) {
                try? finalData.write(to: dest, options: .atomic)
            }
        }
    }

    private func saveToDestinationFolder(
        tempSourceURL: URL,
        subfolderName: String?,
        baseName: String,
        overwriteExisting: Bool
    ) async throws -> URL {
        defer { try? FileManager.default.removeItem(at: tempSourceURL) }
        let ext = tempSourceURL.pathExtension.isEmpty ? "m4a" : tempSourceURL.pathExtension
        let safeBase = FilenameSanitizer.makeSafeFilename(baseName)

        return try withResolvedRootFolder { rootFolder in
            let targetFolder: URL
            if let subfolderName, !subfolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let safeFolder = FilenameSanitizer.makeSafeFilename(subfolderName, fallback: "Album")
                let sub = rootFolder.appendingPathComponent(safeFolder, isDirectory: true)
                try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                targetFolder = sub
            } else {
                targetFolder = rootFolder
            }

            var candidate = targetFolder.appendingPathComponent("\(safeBase).\(ext)")
            if !overwriteExisting {
                var suffix = 2
                while FileManager.default.fileExists(atPath: candidate.path) {
                    candidate = targetFolder.appendingPathComponent("\(safeBase) (\(suffix)).\(ext)")
                    suffix += 1
                }
            }

            if FileManager.default.fileExists(atPath: candidate.path) {
                let staged = targetFolder.appendingPathComponent(".\(UUID().uuidString).tmp")
                defer { try? FileManager.default.removeItem(at: staged) }
                try FileManager.default.copyItem(at: tempSourceURL, to: staged)
                _ = try FileManager.default.replaceItemAt(candidate, withItemAt: staged)
                return candidate
            }
            try FileManager.default.copyItem(at: tempSourceURL, to: candidate)
            return candidate
        }
    }
}

enum ID3v2TagBuilder {
    static func buildTag(for track: MusicTrackMetadata, artworkData: Data?) -> Data {
        var frames = Data()

        func appendTextFrame(id: String, value: String?) {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
                  let idData = id.data(using: .ascii), idData.count == 4,
                  let utf16 = trimmed.data(using: .utf16LittleEndian) else { return }
            var payload = Data([0x01, 0xFF, 0xFE])
            payload.append(utf16)
            frames.append(makeFrame(id: idData, payload: payload))
        }

        appendTextFrame(id: "TIT2", value: track.title)
        appendTextFrame(id: "TPE1", value: track.artist)
        appendTextFrame(id: "TALB", value: track.album)
        appendTextFrame(id: "TPE2", value: track.albumArtist)
        appendTextFrame(id: "TYER", value: track.year)
        appendTextFrame(id: "TCON", value: track.genre)

        if let num = track.trackNumber {
            let value = (track.totalTracks ?? 0) > 0 ? "\(num)/\(track.totalTracks!)" : "\(num)"
            appendTextFrame(id: "TRCK", value: value)
        }

        if let artworkData, !artworkData.isEmpty,
           let idData = "APIC".data(using: .ascii) {
            let isJPEG = artworkData.starts(with: [0xFF, 0xD8])
            let jpeg = isJPEG ? artworkData : (UIImage(data: artworkData)?.jpegData(compressionQuality: 0.94) ?? artworkData)
            var payload = Data([0x00])
            payload.append(contentsOf: "image/jpeg".utf8)
            payload.append(0x00)
            payload.append(0x03)
            payload.append(0x00)
            payload.append(jpeg)
            frames.append(makeFrame(id: idData, payload: payload))
        }

        guard !frames.isEmpty else { return Data() }

        var header = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00])
        header.append(syncsafeInt(frames.count))
        header.append(frames)
        return header
    }

    private static func makeFrame(id: Data, payload: Data) -> Data {
        var frame = Data(capacity: 10 + payload.count)
        frame.append(id)
        var sizeBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &sizeBE) { frame.append(contentsOf: $0) }
        frame.append(contentsOf: [0x00, 0x00])
        frame.append(payload)
        return frame
    }

    private static func syncsafeInt(_ value: Int) -> Data {
        Data([
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ])
    }
}

