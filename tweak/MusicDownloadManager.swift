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

enum AlbumDownloadState: Equatable {
    case notDownloaded
    case partiallyDownloaded(existingCount: Int, missingTracks: [AlbumTrackItem])
    case alreadyDownloaded(totalCount: Int)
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

    static func parse(_ content: String, baseURL: URL) -> ParsedPlaylist {
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        // Check for master playlist first (#EXT-X-STREAM-INF).
        for (index, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") {
            let nextIndex = index + 1
            if nextIndex < lines.count, !lines[nextIndex].hasPrefix("#"),
               let variant = URL(string: lines[nextIndex], relativeTo: baseURL)?.absoluteURL {
                return .master(variantURL: variant)
            }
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

    private static func parseKeyTag(_ line: String, baseURL: URL) -> KeyInfo {
        let method = extractAttribute("METHOD", from: line) ?? "NONE"
        let uriString = extractAttribute("URI", from: line)
        let keyURL = uriString.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL }
        let ivHex = extractAttribute("IV", from: line)
        let ivData = ivHex.flatMap(parseHexData)
        return KeyInfo(method: method.uppercased(), keyURL: keyURL, iv: ivData)
    }

    private static func extractAttribute(_ name: String, from line: String) -> String? {
        let pattern = "\(name)=(\"([^\"]*)\"|([^,]*))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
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

/// Demuxes 188-byte MPEG-TS segments carrying AAC/MPEG audio PES packets (stream_id 0xC0...0xDF) into raw elementary audio.
enum MPEGTSToAudioDemuxer {
    static func extractAudioPayload(from tsData: Data) -> Data {
        let packetSize = 188
        guard tsData.count >= packetSize else { return Data() }

        // Locate first 0x47 sync byte if offset slightly.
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
                // Adaptation field only, no payload.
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
                // Look for PES start code prefix 0x00 0x00 0x01 and audio stream ID 0xC0..0xDF.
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
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let parts = raw.components(separatedBy: invalid).joined(separator: "_")
        let trimmed = parts.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.prefix(120))
    }
}

@MainActor
final class MusicDownloadManager {
    private enum Keys {
        static let folderBookmark = "vkm_music_folder_bookmark"
        static let folderName = "vkm_music_folder_name"
        static let saveAsMP3 = "vkm_music_save_as_mp3"
    }

    var currentTrack: MusicTrackMetadata?
    var isTrackPlaying: Bool = false
    var currentAlbum: MusicAlbumMetadata?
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
    private var activeAlbumTask: Task<Void, Never>?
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

    func updateFromJS(_ body: [String: Any]) {
        let kind = (body["kind"] as? String) ?? "currentTrack"
        if kind == "playbackState" {
            let playing = (body["isPlaying"] as? Bool) ?? false
            if playing && !isTrackPlaying {
                activatePlaybackAudioSession()
            }
            isTrackPlaying = playing
            return
        }
        if kind == "albumContext" {
            guard let albumDict = body["album"] as? [String: Any],
                  let rawTracks = albumDict["tracks"] as? [[String: Any]],
                  !rawTracks.isEmpty else {
                currentAlbum = nil
                return
            }
            let rawAlbumTitle = (albumDict["title"] as? String) ?? "Альбом VK"
            let albumTitle = FilenameSanitizer.cleanAlbumTitle(rawAlbumTitle)
            let albumArtist = (albumDict["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let albumYear = (albumDict["year"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let albumGenre = (albumDict["genre"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let albumCover = (albumDict["coverURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            let tracks: [AlbumTrackItem] = rawTracks.enumerated().compactMap { idx, dict in
                guard let fullId = dict["fullId"] as? String, !fullId.isEmpty else { return nil }
                let title = (dict["title"] as? String) ?? "Трек \(idx + 1)"
                let artist = (dict["artist"] as? String) ?? albumArtist
                let cover = (dict["coverURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? albumCover
                let trackNum = (dict["trackNumber"] as? Int) ?? (idx + 1)
                let direct = (dict["directUrl"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
                return AlbumTrackItem(
                    fullId: fullId,
                    title: title,
                    artist: artist,
                    album: albumTitle,
                    coverURL: cover,
                    trackNumber: trackNum,
                    directURL: direct
                )
            }
            let parsed = tracks.isEmpty ? nil : MusicAlbumMetadata(
                title: albumTitle,
                artist: albumArtist,
                year: albumYear,
                genre: albumGenre,
                coverURL: albumCover,
                tracks: tracks
            )
            if currentAlbum != parsed {
                currentAlbum = parsed
            }
            return
        }

        updateTrackFromJS(body)
    }

    func updateTrackFromJS(_ body: [String: Any]) {
        guard let urlStr = body["url"] as? String,
              let url = URL(string: urlStr) else {
            return
        }
        let lowerPath = url.path.lowercased()
        if lowerPath.hasSuffix(".ts") || lowerPath.hasSuffix(".m4s") || lowerPath.contains("seg-") {
            return
        }
        let title = (body["title"] as? String) ?? ""
        let artist = (body["artist"] as? String) ?? ""
        let rawAlbum = (body["album"] as? String).flatMap { $0.isEmpty ? nil : FilenameSanitizer.cleanAlbumTitle($0) }
        let cover = (body["coverURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let duration = body["duration"] as? String
        let track = MusicTrackMetadata(
            title: title,
            artist: artist,
            album: rawAlbum ?? currentAlbum?.title,
            albumArtist: currentAlbum?.artist,
            year: currentAlbum?.year,
            genre: currentAlbum?.genre,
            coverURL: cover ?? currentAlbum?.coverURL,
            trackNumber: nil,
            totalTracks: nil,
            streamURL: url,
            durationText: duration
        )
        if currentTrack != track {
            currentTrack = track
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
            // Keep existing folder if bookmark could not be created.
        }
    }

    func resetToDefaultFolder() {
        folderBookmarkData = nil
        selectedFolderName = "Файлы → VK Music"
        UserDefaults.standard.removeObject(forKey: Keys.folderBookmark)
        UserDefaults.standard.removeObject(forKey: Keys.folderName)
    }

    func clearFinishedDownloads() {
        downloads.removeAll { !$0.status.isActive }
        postProgressAndLibraryChanged()
    }

    func removeDownload(id: UUID) {
        cancelDownload(id: id)
        downloads.removeAll { $0.id == id }
        postProgressAndLibraryChanged()
    }

    func cancelDownload(id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        if let idx = downloads.firstIndex(where: { $0.id == id }), downloads[idx].status.isActive {
            downloads[idx].status = .cancelled
        }
        postProgressAndLibraryChanged()
    }

    func cancelAllDownloads() {
        activeAlbumTask?.cancel()
        activeAlbumTask = nil
        activeBatchAlbumTitle = nil
        activeBatchAlbumKey = nil
        activeBatchTotal = 0
        activeBatchCompleted = 0
        for (_, task) in activeTasks {
            task.cancel()
        }
        activeTasks.removeAll()
        for idx in downloads.indices where downloads[idx].status.isActive {
            downloads[idx].status = .cancelled
        }
        postProgressAndLibraryChanged()
    }

    func retryDownload(id: UUID, userAgent: String?) {
        guard let existing = downloads.first(where: { $0.id == id }),
              let track = existing.track else { return }
        downloads.removeAll { $0.id == id }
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
        postProgressAndLibraryChanged()
        Task {
            for item in retryable {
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
        }
    }

    private func activatePlaybackAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback {
                try session.setCategory(.playback, mode: .default)
            }
            try session.setActive(true)
        } catch {
            // Non-fatal; playback continues in foreground.
        }
    }

    /// Returns the set of track `fullId`s that already exist in the album's destination folder.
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

    /// Inspects the destination folder to check whether an album is already fully or partially downloaded.
    func inspectAlbumDownloadState(_ album: MusicAlbumMetadata) -> AlbumDownloadState {
        let existing = existingTrackIds(in: album)
        if existing.isEmpty {
            return .notDownloaded
        }
        let missing = album.tracks.filter { !existing.contains($0.fullId) }
        if missing.isEmpty {
            return .alreadyDownloaded(totalCount: album.tracks.count)
        }
        return .partiallyDownloaded(existingCount: existing.count, missingTracks: missing)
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
                BackgroundTransferKeeper.shared.end()
                postProgressAndLibraryChanged()
            }
            var artworkByURL: [URL: Data] = [:]
            var albumCoverData: Data?
            if let coverURL = album.coverURL {
                if let data = await fetchArtworkData(from: coverURL, userAgent: userAgent) {
                    artworkByURL[coverURL] = data
                    albumCoverData = data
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
                guard let urlString, let streamURL = URL(string: urlString) else {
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
                        artworkByURL[trackCoverURL] = fetched
                        trackArt = fetched
                        if albumCoverData == nil {
                            albumCoverData = fetched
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
        Task {
            await startTrackedDownload(
                track: track,
                subfolderName: subfolderName,
                prefetchedArtwork: nil,
                overwriteExisting: overwriteExisting,
                userAgent: userAgent
            )
            postProgressAndLibraryChanged()
        }
    }

    @discardableResult
    private func startTrackedDownload(
        track: MusicTrackMetadata,
        subfolderName: String?,
        prefetchedArtwork: Data?,
        overwriteExisting: Bool,
        userAgent: String?
    ) async -> Bool {
        let prefix = track.trackNumber.map { String(format: "%02d - ", $0) } ?? ""
        let fileDisplayName = prefix + track.displayTitle
        let item = MusicDownloadItem(
            displayName: fileDisplayName,
            subtitle: subfolderName ?? selectedFolderName,
            track: track,
            subfolderName: subfolderName,
            startedAt: Date(),
            status: .downloading(0.05)
        )
        downloads.insert(item, at: 0)
        let itemId = item.id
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
        await task.value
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
        let cookies = await fetchCookies(for: track.streamURL)
        if Task.isCancelled {
            updateStatus(id: itemId, status: .cancelled)
            return false
        }

        let artworkData: Data?
        if let prefetchedArtwork {
            artworkData = prefetchedArtwork
        } else if let coverURL = track.coverURL {
            artworkData = await fetchArtworkData(from: coverURL, userAgent: userAgent)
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
                VKSTLogger.log("DOWNLOAD", "track FAIL '\(fileDisplayName)': \(error.localizedDescription)")
                updateStatus(id: itemId, status: .failed(error.localizedDescription))
            }
            return false
        }
    }

    private func fetchArtworkData(from url: URL, userAgent: String?) async -> Data? {
        var req = URLRequest(url: url)
        if let userAgent { req.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        guard let (data, resp) = try? await downloadSession.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return data
    }

    private func updateStatus(id: UUID, status: MusicDownloadItem.Status) {
        guard let idx = downloads.firstIndex(where: { $0.id == id }) else { return }
        var shouldNotify = true
        if case let .downloading(newProg) = status {
            switch downloads[idx].status {
            case .converting, .completed, .cancelled, .failed:
                return
            case let .downloading(oldProg):
                shouldNotify = (newProg - oldProg >= 0.08) || (newProg >= 0.95)
            }
        }
        downloads[idx].status = status
        if shouldNotify {
            NotificationCenter.default.post(name: Notification.Name("VKSTMusicDownloadProgressNotification"), object: nil)
        }
    }

    private func fetchCookies(for url: URL) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                let relevant = cookies.filter { cookie in
                    guard let host = url.host?.lowercased() else { return false }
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
            req.setValue("https://m.vk.com/", forHTTPHeaderField: "Referer")
            if !cookies.isEmpty {
                let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)
                for (k, v) in cookieHeader {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }
            return req
        }

        if ext == "mp3" || ext == "m4a" || ext == "aac" {
            let (data, response) = try await session.data(for: makeRequest(for: url))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
                throw NSError(domain: "VKMusic", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось скачать аудиофайл"])
            }
            onProgress(0.95)
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            if ext == "mp3" {
                let body = Self.stripLeadingID3v2(from: data)
                let tagged = ID3v2TagBuilder.buildTag(for: track, artworkData: artworkData) + body
                try tagged.write(to: out, options: .atomic)
            } else {
                try data.write(to: out, options: .atomic)
            }
            return out
        }

        // Handle HLS .m3u8 playlist
        var playlistURL = url
        var (manifestData, manifestResp) = try await session.data(for: makeRequest(for: playlistURL))
        guard let manifestHTTP = manifestResp as? HTTPURLResponse, (200..<300).contains(manifestHTTP.statusCode),
              let manifestText = String(data: manifestData, encoding: .utf8) else {
            throw NSError(domain: "VKMusic", code: 2, userInfo: [NSLocalizedDescriptionKey: "Не удалось загрузить плейлист .m3u8"])
        }

        var parsed = M3U8PlaylistParser.parse(manifestText, baseURL: playlistURL)
        if case let .master(variantURL) = parsed {
            playlistURL = variantURL
            (manifestData, manifestResp) = try await session.data(for: makeRequest(for: playlistURL))
            guard let variantText = String(data: manifestData, encoding: .utf8) else {
                throw NSError(domain: "VKMusic", code: 3, userInfo: [NSLocalizedDescriptionKey: "Некорректный вариант .m3u8"])
            }
            parsed = M3U8PlaylistParser.parse(variantText, baseURL: playlistURL)
        }

        guard case let .media(segments) = parsed, !segments.isEmpty else {
            throw NSError(domain: "VKMusic", code: 4, userInfo: [NSLocalizedDescriptionKey: "В плейлисте нет аудиосегментов (возможно, DRM)"])
        }

        var keyCache: [URL: Data] = [:]
        var demuxedAudio = Data()

        for (index, segment) in segments.enumerated() {
            try Task.checkCancellation()
            var (segData, segResp) = try await session.data(for: makeRequest(for: segment.url))
            guard let segHTTP = segResp as? HTTPURLResponse, (200..<300).contains(segHTTP.statusCode) else {
                throw NSError(domain: "VKMusic", code: 5, userInfo: [NSLocalizedDescriptionKey: "Ошибка загрузки сегмента \(index + 1)"])
            }

            if let keyInfo = segment.key, keyInfo.method != "NONE" {
                guard keyInfo.method == "AES-128", let keyURL = keyInfo.keyURL else {
                    throw NSError(domain: "VKMusic", code: 6, userInfo: [NSLocalizedDescriptionKey: "Поток защищён неподдерживаемым типом шифрования (\(keyInfo.method))"])
                }
                let keyData: Data
                if let cached = keyCache[keyURL] {
                    keyData = cached
                } else {
                    let (fetchedKey, _) = try await session.data(for: makeRequest(for: keyURL))
                    keyCache[keyURL] = fetchedKey
                    keyData = fetchedKey
                }
                let iv = keyInfo.iv ?? AES128Decryptor.sequenceIV(for: segment.sequenceNumber)
                guard let decrypted = AES128Decryptor.decryptCBC(data: segData, key: keyData, iv: iv) else {
                    throw NSError(domain: "VKMusic", code: 7, userInfo: [NSLocalizedDescriptionKey: "Не удалось расшифровать аудиосегмент"])
                }
                segData = decrypted
            }

            if segment.url.pathExtension.lowercased() == "ts" || (segData.first == 0x47 && segData.count >= 188) {
                let extracted = MPEGTSToAudioDemuxer.extractAudioPayload(from: segData)
                let rawChunk = extracted.isEmpty ? segData : extracted
                demuxedAudio.append(Self.stripLeadingID3v2(from: rawChunk))
            } else {
                demuxedAudio.append(Self.stripLeadingID3v2(from: segData))
            }

            let fraction = min(0.98, Double(index + 1) / Double(segments.count))
            onProgress(fraction)
        }

        guard !demuxedAudio.isEmpty else {
            throw NSError(domain: "VKMusic", code: 8, userInfo: [NSLocalizedDescriptionKey: "Получен пустой аудиопоток"])
        }

        let elementaryExt = Self.detectElementaryAudioExtension(from: demuxedAudio)
        if saveAsMP3 && elementaryExt == "mp3" {
            let mp3URL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
            try Self.writeMP3WithID3Tag(to: mp3URL, audioData: demuxedAudio, track: track, artworkData: artworkData)
            return mp3URL
        }

        let rawAudioURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(elementaryExt)")
        try demuxedAudio.write(to: rawAudioURL, options: .atomic)

        // Convert raw MP3/AAC stream to clean .m4a container with full ID3/iTunes metadata & cover art.
        let m4aURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: rawAudioURL)
        if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
            exporter.metadata = Self.buildMetadataItems(for: track, artworkData: artworkData)
            if #available(iOS 18.0, *) {
                try? await exporter.export(to: m4aURL, as: .m4a)
            } else {
                exporter.outputURL = m4aURL
                exporter.outputFileType = .m4a
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    exporter.exportAsynchronously {
                        continuation.resume()
                    }
                }
            }
            if FileManager.default.fileExists(atPath: m4aURL.path) {
                try? FileManager.default.removeItem(at: rawAudioURL)
                return m4aURL
            }
        }

        return rawAudioURL
    }

    /// Streams ID3v2 tag and audio payload directly to disk without duplicating the audio buffer in RAM.
    private static func writeMP3WithID3Tag(to url: URL, audioData: Data, track: MusicTrackMetadata, artworkData: Data?) throws {
        let tag = ID3v2TagBuilder.buildTag(for: track, artworkData: artworkData)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        if !tag.isEmpty {
            try handle.write(contentsOf: tag)
        }
        try handle.write(contentsOf: audioData)
    }

    /// Strips leading ID3v2 tags from individual HLS segments so concatenated MP3/AAC frames keep accurate full duration.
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

    /// Detects whether demuxed HLS audio is MP3 (MPEG Layer III) or ADTS AAC so AVURLAsset parses full duration cleanly.
    private static func detectElementaryAudioExtension(from data: Data) -> String {
        let limit = min(data.count - 1, 2048)
        guard limit > 0 else { return "aac" }
        for i in 0..<limit {
            let b0 = data[data.startIndex + i]
            let b1 = data[data.startIndex + i + 1]
            if b0 == 0xFF && (b1 & 0xE0) == 0xE0 {
                let layerBits = (b1 >> 1) & 0x03
                if layerBits == 0x01 { // Layer III (MP3)
                    return "mp3"
                }
                if layerBits == 0x00 { // ADTS AAC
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
            let normalized = UIImage(data: artworkData)?.jpegData(compressionQuality: 0.92) ?? artworkData
            let artItem = AVMutableMetadataItem()
            artItem.identifier = .commonIdentifierArtwork
            artItem.value = normalized as NSData
            let isPNG = normalized.starts(with: [0x89, 0x50, 0x4E, 0x47])
            artItem.dataType = (isPNG ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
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

    func listDownloadedAlbums() -> [DownloadedAlbumFolder] {
        let audioExts: Set<String> = ["mp3", "m4a", "aac"]
        return withResolvedRootFolder { rootFolder in
            let fm = FileManager.default
            guard let entries = try? fm.contentsOfDirectory(
                at: rootFolder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }

            var albums: [DownloadedAlbumFolder] = []
            var looseAudio: [URL] = []

            for entry in entries {
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    guard let children = try? fm.contentsOfDirectory(
                        at: entry,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    ) else { continue }
                    let audio = children
                        .filter { audioExts.contains($0.pathExtension.lowercased()) }
                        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    guard !audio.isEmpty else { continue }
                    let cover = children.first {
                        let lower = $0.lastPathComponent.lowercased()
                        return lower == "cover.jpg" || lower == "cover.jpeg" || lower == "cover.png"
                    }
                    albums.append(
                        DownloadedAlbumFolder(
                            id: entry.path,
                            name: entry.lastPathComponent,
                            folderURL: entry,
                            audioFiles: audio,
                            coverURL: cover
                        )
                    )
                } else if audioExts.contains(entry.pathExtension.lowercased()) {
                    looseAudio.append(entry)
                }
            }

            albums.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !looseAudio.isEmpty {
                looseAudio.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                albums.append(
                    DownloadedAlbumFolder(
                        id: rootFolder.path,
                        name: "Отдельные треки",
                        folderURL: rootFolder,
                        audioFiles: looseAudio,
                        coverURL: nil
                    )
                )
            }
            return albums
        }
    }

    func readFileData(at fileURL: URL) -> Data? {
        withResolvedRootFolder { _ in
            try? Data(contentsOf: fileURL)
        }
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

            var candidate = targetFolder.appendingPathComponent("\(baseName).\(ext)")
            if !overwriteExisting {
                var suffix = 2
                while FileManager.default.fileExists(atPath: candidate.path) {
                    candidate = targetFolder.appendingPathComponent("\(baseName) (\(suffix)).\(ext)")
                    suffix += 1
                }
            }

            if FileManager.default.fileExists(atPath: candidate.path) {
                try FileManager.default.removeItem(at: candidate)
            }
            try FileManager.default.copyItem(at: tempSourceURL, to: candidate)
            return candidate
        }
    }
}

/// Pure-Swift ID3v2.3 tag builder so MP3 files carry full Unicode metadata and JPEG cover art (compatible with Yandex Music).
enum ID3v2TagBuilder {
    static func buildTag(for track: MusicTrackMetadata, artworkData: Data?) -> Data {
        var frames = Data()

        func appendTextFrame(id: String, value: String?) {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
                  let idData = id.data(using: .ascii), idData.count == 4,
                  let utf16 = trimmed.data(using: .utf16LittleEndian) else { return }
            var payload = Data([0x01, 0xFF, 0xFE]) // UTF-16 with BOM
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
            var payload = Data([0x00]) // ISO-8859-1 description
            payload.append(contentsOf: "image/jpeg".utf8)
            payload.append(0x00) // MIME null terminator
            payload.append(0x03) // Front cover
            payload.append(0x00) // Empty description terminator
            payload.append(jpeg)
            frames.append(makeFrame(id: idData, payload: payload))
        }

        guard !frames.isEmpty else { return Data() }

        var header = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00]) // ID3v2.3.0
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


