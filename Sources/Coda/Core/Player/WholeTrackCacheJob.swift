import Combine
import Foundation

/// Downloads one whole song into the song cache in the background, replacing
/// any lower-quality copy already cached (a better copy is never replaced:
/// `AudioCache` refuses, and that counts as finished). Started when playback
/// settles on a stream — a quality switch, or a song starting to play — so
/// the cached copy ends up the tier actually being heard, not only whatever
/// prefetch or streaming happened to leave behind.
///
/// The job is independent of playback: it runs in its own detached task, so
/// pausing, seeking, buffering or changing the queue does not cancel it.
/// Only `cancel` or a newer job for the same song at a higher tier stops it.
/// Large files come down over four range connections at once; any failure
/// there (a server without ranges, a short segment) falls back to one
/// connection. Encrypted sources are downloaded whole and decrypted through
/// the existing path (`ContentDecryption`), like `QueuePrefetcher.store`.
@MainActor
final class WholeTrackCacheJob: ObservableObject {
    static let shared = WholeTrackCacheJob()

    /// One job's identity: the song, at the tier that was asked for.
    struct Key: Hashable, Sendable {
        let trackID: Int
        let quality: String
    }

    enum Phase: Equatable, Sendable {
        case downloading
        case decrypting
        case committing
        case finished
        case failed(String)
        case cancelled

        var isRunning: Bool {
            switch self {
            case .downloading, .decrypting, .committing: return true
            case .finished, .failed, .cancelled: return false
            }
        }
    }

    struct Progress: Equatable, Sendable {
        /// 0...1. Reaches 1 only when the copy is committed (or was already
        /// cached at as good a tier); while downloading it is the received
        /// share of `totalBytes`, and stays 0 when the total is unknown.
        var fraction: Double = 0
        var receivedBytes: Int64 = 0
        /// Nil when the server did not say and the caller did not either.
        var totalBytes: Int64? = nil
        var phase: Phase = .downloading
    }

    /// Progress per song and tier, for the UI to observe. Finished and
    /// failed entries stay until pruned (the newest few dozen are kept) or
    /// replaced by a new job for the same key.
    @Published private(set) var progress: [Key: Progress] = [:]

    private let cache: AudioCache
    private let cacheLimitMB: @Sendable () async -> Int
    private var workers: [Key: (token: UUID, task: Task<Void, Never>)] = [:]
    private var pendingTracks: [Key: Track] = [:]

    /// Files at least this large are fetched in segments; below it one
    /// connection is as fast and simpler. Matches the encrypted-file path.
    nonisolated static let segmentThreshold: Int64 = 4 * 1024 * 1024
    nonisolated static let segmentCount = 4

    init(cache: AudioCache = .shared,
         cacheLimitMB: @escaping @Sendable () async -> Int = { await SettingsManager.shared.effectiveAudioCacheSizeMB() }) {
        self.cache = cache
        self.cacheLimitMB = cacheLimitMB
    }

    func progress(trackID: Int, quality: String) -> Progress? {
        progress[Key(trackID: trackID, quality: quality)]
    }

    func fraction(trackID: Int, quality: String) -> Double? {
        progress(trackID: trackID, quality: quality)?.fraction
    }

    func isRunning(trackID: Int, quality: String) -> Bool {
        workers[Key(trackID: trackID, quality: quality)] != nil
    }

    /// Starts caching `url` as `track` at `quality`, unless that is already
    /// under way. A running job for the same song at a lower tier is
    /// superseded (cancelled); one at the same or a higher tier makes this
    /// a no-op. When the cache already holds a copy served at `servedQuality`
    /// or better, nothing is downloaded and the progress reads finished —
    /// pass `force` to fetch anyway (a same-tier copy from another source).
    ///
    /// - Parameters:
    ///   - quality: the tier asked for, as the cache records it
    ///     (`AudioQuality.rawValue`).
    ///   - servedQuality: the tier `url` actually serves; defaults to
    ///     `quality`. Replacement is judged by this tier.
    ///   - source: the source the cache records, as playback records it.
    ///   - origin: the source and goal the cache records with the file.
    ///   - fileExtension: when the caller knows the container; otherwise it
    ///     is taken from the address, the content type, or the file header.
    ///   - expectedByteCount: the size the source reported, when it did.
    ///   - headers: extra request headers (a custom source's, say); the
    ///     usual user agent is sent unless overridden here.
    ///   - allowsExpensiveNetwork: this is work the listener asked for (a
    ///     quality switch, the song now playing), so it is not held to
    ///     prefetch's free-network rule unless the caller says otherwise.
    /// - Returns: whether a job is now running for this key. False means an
    ///   equal-or-better job already covers it.
    @discardableResult
    func start(track: Track, url: URL, quality: String, servedQuality: String? = nil,
               servedBitrate: Int? = nil, source: AudioCacheSource = .netease,
               origin: AudioCacheOrigin = AudioCacheOrigin(), fileExtension: String? = nil,
               expectedByteCount: Int64? = nil, headers: [String: String] = [:],
               allowsExpensiveNetwork: Bool = true, force: Bool = false) -> Bool {
        let key = Key(trackID: track.id, quality: quality)
        if workers[key] != nil { return false }
        for other in Array(workers.keys) where other.trackID == track.id {
            guard AudioCache.rank(other.quality) < AudioCache.rank(quality) else { return false }
            cancel(other)
        }
        let token = UUID()
        let request = Request(trackID: track.id, url: url, quality: quality,
                              servedQuality: servedQuality ?? quality, servedBitrate: servedBitrate,
                              source: source, origin: origin, fileExtension: fileExtension,
                              expectedByteCount: expectedByteCount, headers: headers,
                              allowsExpensiveNetwork: allowsExpensiveNetwork, force: force)
        progress[key] = Progress(totalBytes: expectedByteCount)
        pendingTracks[key] = track
        let cache = cache, cacheLimitMB = cacheLimitMB
        let throttle = ReportThrottle()
        let report: @Sendable (Int64, Int64?, Phase) -> Void = { [weak self] received, total, phase in
            guard throttle.shouldReport(received: received, total: total, phase: phase) else { return }
            Task { @MainActor [weak self] in
                self?.report(key: key, token: token, received: received, total: total, phase: phase)
            }
        }
        let task = Task.detached(priority: .utility) { [weak self] in
            let outcome = await Self.run(request, cache: cache, cacheLimitMB: cacheLimitMB, report: report)
            await self?.finish(key: key, token: token, outcome: outcome)
        }
        workers[key] = (token, task)
        return true
    }

    /// `start(track:url:quality:…)` at a typed tier.
    @discardableResult
    func start(track: Track, url: URL, quality: AudioQuality, servedQuality: AudioQuality? = nil,
               servedBitrate: Int? = nil, source: AudioCacheSource = .netease,
               origin: AudioCacheOrigin = AudioCacheOrigin(), fileExtension: String? = nil,
               expectedByteCount: Int64? = nil, headers: [String: String] = [:],
               allowsExpensiveNetwork: Bool = true, force: Bool = false) -> Bool {
        start(track: track, url: url, quality: quality.rawValue, servedQuality: servedQuality?.rawValue,
              servedBitrate: servedBitrate, source: source, origin: origin, fileExtension: fileExtension,
              expectedByteCount: expectedByteCount, headers: headers,
              allowsExpensiveNetwork: allowsExpensiveNetwork, force: force)
    }

    /// Stops one job. Its progress reads cancelled at once; a job started
    /// again for the same key is a new job, and the old one's late finish
    /// cannot overwrite it.
    func cancel(trackID: Int, quality: String) {
        cancel(Key(trackID: trackID, quality: quality))
    }

    func cancelAll() {
        for key in Array(workers.keys) { cancel(key) }
    }

    /// Waits for the job now running for this key, if any. A cancelled job
    /// is already gone from the table, so this does not wait for it to wind
    /// down.
    func awaitCompletion(trackID: Int, quality: String) async {
        await workers[Key(trackID: trackID, quality: quality)]?.task.value
    }

    func clearProgress(trackID: Int, quality: String) {
        let key = Key(trackID: trackID, quality: quality)
        guard workers[key] == nil else { return }
        progress[key] = nil
    }

    private func cancel(_ key: Key) {
        guard let worker = workers.removeValue(forKey: key) else { return }
        worker.task.cancel()
        pendingTracks[key] = nil
        progress[key]?.phase = .cancelled
        pruneProgress()
    }

    private func report(key: Key, token: UUID, received: Int64, total: Int64?, phase: Phase) {
        guard workers[key]?.token == token, var current = progress[key] else { return }
        current.receivedBytes = received
        if let total, total > 0 { current.totalBytes = total }
        current.phase = phase
        if let total = current.totalBytes, total > 0 {
            current.fraction = min(1, max(0, Double(received) / Double(total)))
        }
        progress[key] = current
        if let tier = AudioQuality(rawValue: key.quality) {
            QualityCacheProgress.shared.update(trackID: key.trackID, quality: tier,
                                               fraction: current.totalBytes == nil ? nil : current.fraction)
        }
    }

    private func finish(key: Key, token: UUID, outcome: Outcome) {
        guard workers[key]?.token == token else { return }
        workers[key] = nil
        let track = pendingTracks.removeValue(forKey: key)
        var current = progress[key] ?? Progress()
        switch outcome {
        case .finished:
            current.phase = .finished
            current.fraction = 1
            if let total = current.totalBytes { current.receivedBytes = max(current.receivedBytes, total) }
        case .failed(let message):
            current.phase = .failed(message)
        case .cancelled:
            current.phase = .cancelled
        }
        progress[key] = current
        if let tier = AudioQuality(rawValue: key.quality) {
            if current.phase == .finished {
                QualityCacheProgress.shared.finish(trackID: key.trackID, quality: tier)
            } else if !current.phase.isRunning {
                QualityCacheProgress.shared.clear()
            }
        }
        pruneProgress()
        if case .finished = outcome, let track {
            // Metadata and artwork the cached song shows offline, like a
            // download or a prefetched song.
            Task { await QueuePrefetcher.keepPlaybackData(track: track) }
        }
    }

    /// Keeps the table bounded over a long session: running jobs and the
    /// newest few dozen finished ones stay.
    private func pruneProgress() {
        while progress.count > 64,
              let stale = progress.first(where: { workers[$0.key] == nil && !$0.value.phase.isRunning })?.key {
            progress[stale] = nil
        }
    }
}

// MARK: - The worker

extension WholeTrackCacheJob {
    fileprivate struct Request: Sendable {
        let trackID: Int
        let url: URL
        let quality: String
        let servedQuality: String
        let servedBitrate: Int?
        let source: AudioCacheSource
        let origin: AudioCacheOrigin
        let fileExtension: String?
        let expectedByteCount: Int64?
        let headers: [String: String]
        let allowsExpensiveNetwork: Bool
        let force: Bool
    }

    fileprivate enum Outcome: Sendable {
        case finished
        case failed(String)
        case cancelled
    }

    fileprivate typealias Report = @Sendable (Int64, Int64?, Phase) -> Void

    /// One plain file ready to commit, and what is known about its type.
    private struct PlainFile {
        let url: URL
        let contentType: String?
        let decryptedExtension: String?

        var byteCount: Int64 {
            Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    fileprivate nonisolated static func run(_ request: Request, cache: AudioCache,
                                cacheLimitMB: @Sendable () async -> Int, report: @escaping Report) async -> Outcome {
        do {
            try Task.checkCancellation()
            // As good a copy is already cached: nothing to fetch. Judged by
            // the tier the cached copy serves, as replacement is.
            if !request.force,
               let existing = try await cache.storedEntry(for: request.trackID),
               AudioCache.rank(existing.metadata.servedQuality) >= AudioCache.rank(request.servedQuality) {
                report(existing.metadata.byteCount, existing.metadata.byteCount, .committing)
                return .finished
            }
            let limitMB = await cacheLimitMB()
            if let expected = request.expectedByteCount, expected > 0,
               !CachingAudioResourceLoader.canCache(contentLength: expected, maximumSizeMB: limitMB) {
                return .failed(String(localized: "整首缓存超过缓存上限，未能保留"))
            }
            let plain = try await plainFile(for: request, report: report)
            var kept = false
            defer { if !kept { try? FileManager.default.removeItem(at: plain.url) } }
            try Task.checkCancellation()
            report(plain.byteCount, plain.byteCount, .committing)
            try await commit(plain, request: request, cache: cache, limitMB: limitMB)
            kept = true
            return .finished
        } catch is CancellationError {
            return .cancelled
        } catch let error as URLError where error.code == .cancelled {
            return .cancelled
        } catch AudioCacheError.keepsBetterCopy {
            // A better copy arrived while this one was downloading.
            return .finished
        } catch {
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// The song as a plain local file: a decrypted copy already on disk is
    /// copied (the cache keeps its own, as prefetch does), an encrypted
    /// address is downloaded whole and decrypted, anything else is
    /// downloaded whole.
    private nonisolated static func plainFile(for request: Request, report: @escaping Report) async throws -> PlainFile {
        let fileManager = FileManager.default
        if request.url.isFileURL {
            let copy = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fileManager.copyItem(at: request.url, to: copy)
            let count = Int64((try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            report(count, count, .downloading)
            return PlainFile(url: copy, contentType: nil,
                             decryptedExtension: request.url.pathExtension.isEmpty ? nil : request.url.pathExtension)
        }
        let lock = try ContentDecryption.fileLock(for: request.url)
        let remote = ContentDecryption.remote(request.url)
        if lock == nil, ContentDecryption.looksEncrypted(remote) {
            // An encrypted container whose address carries no key: the
            // existing path finds the key, downloads and decrypts. It
            // reports no progress, so the phase says what is happening.
            report(0, request.expectedByteCount, .decrypting)
            let local = try await ContentDecryption.playable(request.url)
            guard local.isFileURL else { throw EncryptedAudio.Failure.noKey }
            let copy = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fileManager.copyItem(at: local, to: copy)
            return PlainFile(url: copy, contentType: nil,
                             decryptedExtension: local.pathExtension.isEmpty ? nil : local.pathExtension)
        }
        var urlRequest = URLRequest(url: NeteaseCDNHost.preferred(for: remote))
        urlRequest.allowsExpensiveNetworkAccess = request.allowsExpensiveNetwork
        urlRequest.allowsConstrainedNetworkAccess = request.allowsExpensiveNetwork
        urlRequest.setValue(CustomAudioSource.lxUserAgent, forHTTPHeaderField: "User-Agent")
        if lock != nil {
            for (field, value) in EncryptedAudio.downloadHeaders(for: remote) {
                urlRequest.setValue(value, forHTTPHeaderField: field)
            }
        }
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        let (downloaded, contentType) = try await download(urlRequest, expected: request.expectedByteCount, report: report)
        guard let lock else {
            return PlainFile(url: downloaded, contentType: contentType, decryptedExtension: nil)
        }
        defer { try? fileManager.removeItem(at: downloaded) }
        let count = Int64((try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        report(count, count, .decrypting)
        let plain = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let decrypt = Task.detached(priority: .utility) { try lock.decryptFile(downloaded, to: plain) }
        let container = try await withTaskCancellationHandler { try await decrypt.value } onCancel: { decrypt.cancel() }
        return PlainFile(url: plain, contentType: nil, decryptedExtension: container.fileExtension)
    }

    /// Moves the plain file into the cache, replacing a lower-quality copy.
    /// The same commit `QueuePrefetcher.store` makes; `AudioCache` itself
    /// refuses to replace a better copy, at `beginWrite` and again at
    /// commit, and removes the replaced file once no lease holds it.
    private nonisolated static func commit(_ plain: PlainFile, request: Request, cache: AudioCache, limitMB: Int) async throws {
        let fileManager = FileManager.default
        let byteCount = plain.byteCount
        guard byteCount > 0 else { throw URLError(.zeroByteResource) }
        guard CachingAudioResourceLoader.canCache(contentLength: byteCount, maximumSizeMB: limitMB) else {
            throw Failure.tooLargeForCache
        }
        guard let fileExtension = plain.decryptedExtension.flatMap(sanitized)
            ?? request.fileExtension.flatMap(sanitized)
            ?? CachingAudioResourceLoader.fileExtension(for: ContentDecryption.remote(request.url),
                                                        contentType: plain.contentType).flatMap(sanitized)
            ?? (try? WholeFileDownload.audioHeader(of: plain.url))
                .flatMap({ WholeFileDownload.fileExtension(header: $0) }).flatMap(sanitized)
        else { throw Failure.unknownFormat }
        let session = try await cache.beginWrite(trackID: request.trackID, requestedQuality: request.quality,
                                                 servedQuality: request.servedQuality, source: request.source,
                                                 servedBitrate: request.servedBitrate, origin: request.origin,
                                                 fileExtension: fileExtension, maximumSizeMB: limitMB)
        do {
            try fileManager.removeItem(at: session.partialFileURL)
            try fileManager.moveItem(at: plain.url, to: session.partialFileURL)
        } catch {
            try? await cache.discard(session)
            throw error
        }
        switch try await cache.commitAndRetain(session, byteCount: byteCount, contentType: plain.contentType) {
        case .retained(_, let lease):
            try? await cache.release(lease)
        case .deferredDiscard, .rejectedForCurrentLimit:
            try? await cache.discard(session)
            throw Failure.tooLargeForCache
        }
    }

    enum Failure: LocalizedError {
        case tooLargeForCache
        case unknownFormat

        var errorDescription: String? {
            switch self {
            case .tooLargeForCache: return String(localized: "整首缓存超过缓存上限，未能保留")
            case .unknownFormat: return String(localized: "无法识别的文件格式")
            }
        }
    }

    private nonisolated static func sanitized(_ fileExtension: String) -> String? {
        let value = fileExtension.lowercased()
        guard !value.isEmpty, value.count <= 10,
              value.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) else { return nil }
        return CachingAudioResourceLoader.resourceContentType(for: value) == nil ? nil : value
    }
}

// MARK: - Downloading: four range connections, one-connection fallback

extension WholeTrackCacheJob {
    /// The whole file at `request`: in `segmentCount` range segments at
    /// once when the server answers ranges and the file is large enough to
    /// be worth it, else in one connection. A segmented attempt that fails
    /// for any reason other than cancellation is retried whole in one
    /// connection, which itself fails over to the CDN twin once, as
    /// prefetch does. Returns the file and its content type.
    fileprivate nonisolated static func download(_ request: URLRequest, expected: Int64?,
                                     report: @escaping Report) async throws -> (URL, String?) {
        if let probe = await probe(request), probe.total >= segmentThreshold {
            do {
                let file = try await segmented(request, total: probe.total, report: report)
                if let url = request.url { NeteaseCDNHost.markReachable(url) }
                return (file, probe.contentType)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch {
                // Ranges refused or a segment came up short: one connection
                // below still gets the song. Progress starts over.
                report(0, expected ?? probe.total, .downloading)
            }
        }
        return try await single(request, expected: expected, report: report, canFailover: true)
    }

    /// Whether the server answers ranges, and the file's total size and
    /// type when it does. One byte is asked for and the transfer is dropped
    /// as soon as the headers answer, so a server that ignores ranges does
    /// not send the whole file into the probe.
    private nonisolated static func probe(_ request: URLRequest) async -> (total: Int64, contentType: String?)? {
        var probe = request
        probe.timeoutInterval = 8
        probe.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: probe) else { return nil }
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              let total = http.value(forHTTPHeaderField: "Content-Range")?
                  .split(separator: "/").last.flatMap({ Int64($0) }), total > 0
        else { return nil }
        return (total, http.mimeType ?? http.value(forHTTPHeaderField: "Content-Type"))
    }

    private nonisolated static func segmented(_ request: URLRequest, total: Int64, report: @escaping Report) async throws -> URL {
        let step = (total + Int64(segmentCount) - 1) / Int64(segmentCount)
        let ranges: [Range<Int64>] = (0..<segmentCount).compactMap { index in
            let lower = Int64(index) * step
            let upper = min(total, lower + step)
            return lower < upper ? lower..<upper : nil
        }
        let counter = ByteCounter(total: total, report: report)
        report(0, total, .downloading)
        let pieces: [Int: URL] = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for (index, range) in ranges.enumerated() {
                group.addTask {
                    var segment = request
                    segment.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)",
                                     forHTTPHeaderField: "Range")
                    let (file, http) = try await SegmentDownloader().download(segment) { received in
                        counter.update(segment: index, received: received)
                    }
                    let count = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
                    let servedTotal = http?.value(forHTTPHeaderField: "Content-Range")?
                        .split(separator: "/").last.flatMap({ Int64($0) })
                    guard http?.statusCode == 206, count == range.count,
                          servedTotal == nil || servedTotal == total else {
                        try? FileManager.default.removeItem(at: file)
                        throw URLError(.badServerResponse)
                    }
                    return (index, file)
                }
            }
            var collected: [Int: URL] = [:]
            do {
                for try await (index, file) in group { collected[index] = file }
            } catch {
                collected.values.forEach { try? FileManager.default.removeItem(at: $0) }
                throw error
            }
            return collected
        }
        defer { pieces.values.forEach { try? FileManager.default.removeItem(at: $0) } }
        let joined = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: joined.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw URLError(.cannotCreateFile)
        }
        do {
            let output = try FileHandle(forWritingTo: joined)
            defer { try? output.close() }
            for index in ranges.indices {
                guard let piece = pieces[index] else { throw URLError(.badServerResponse) }
                // Stream the segment across in chunks: a master-tier
                // segment is tens of megabytes, and holding it whole
                // beside the playing stream is memory pressure the
                // switch does not need.
                let input = try FileHandle(forReadingFrom: piece)
                while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                    try output.write(contentsOf: chunk)
                }
                try? input.close()
            }
        } catch {
            try? FileManager.default.removeItem(at: joined)
            throw error
        }
        report(total, total, .downloading)
        return joined
    }

    private nonisolated static func single(_ request: URLRequest, expected: Int64?, report: @escaping Report,
                               canFailover: Bool) async throws -> (URL, String?) {
        do {
            let (file, http) = try await SegmentDownloader().download(request) { received, servedTotal in
                report(received, servedTotal ?? expected, .downloading)
            }
            guard let http, (200..<300).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: file)
                throw URLError(.badServerResponse)
            }
            if let url = http.url { NeteaseCDNHost.markReachable(url) }
            let count = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            report(count, max(count, expected ?? count), .downloading)
            return (file, http.mimeType ?? http.value(forHTTPHeaderField: "Content-Type"))
        } catch {
            // As in prefetch: a timeout could be mid-body, so only a definite
            // connection failure earns the twin, and only once.
            guard canFailover, !Task.isCancelled, (error as NSError).code != NSURLErrorTimedOut,
                  let url = request.url,
                  let twin = NeteaseCDNHost.failover(from: url, after: error) else { throw error }
            var retry = request
            retry.url = twin
            report(0, expected, .downloading)
            return try await single(retry, expected: expected, report: report, canFailover: false)
        }
    }
}

/// Sums the segments' received bytes into one progress report.
private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var perSegment: [Int: Int64] = [:]
    private let total: Int64
    private let report: WholeTrackCacheJob.Report

    init(total: Int64, report: @escaping WholeTrackCacheJob.Report) {
        self.total = total
        self.report = report
    }

    func update(segment: Int, received: Int64) {
        lock.lock()
        perSegment[segment] = received
        let sum = perSegment.values.reduce(0, +)
        lock.unlock()
        report(sum, total, .downloading)
    }
}

/// Keeps progress reports to a rate the main actor and the UI can use: a
/// phase change always goes through, bytes at most five times a second
/// (a byte-count throttle at fast download speeds floods the main actor
/// with published-progress updates and glass re-renders).
private final class ReportThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastReport = Date.distantPast
    private var lastPhase: WholeTrackCacheJob.Phase?

    func shouldReport(received: Int64, total: Int64?, phase: WholeTrackCacheJob.Phase) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let phaseChanged = phase != lastPhase
        let complete = total.map { received >= $0 } ?? false
        let now = Date()
        guard phaseChanged || complete || received == 0 || now.timeIntervalSince(lastReport) >= 0.2 else {
            return false
        }
        lastReport = now
        lastPhase = phase
        return true
    }
}

/// One download task with byte progress, on its own session so each segment
/// is its own connection. The downloaded file is moved out of the delegate's
/// temporary home before the completion resumes.
private final class SegmentDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, HTTPURLResponse?), Error>?
    private var task: URLSessionDownloadTask?
    /// Held until completion: the downloader is created as a temporary,
    /// so nothing else may be relied on to keep it (or its session, whose
    /// delegate it is) alive while the transfer runs.
    private var session: URLSession?
    private var selfRetain: SegmentDownloader?
    private var movedFile: URL?
    private var response: HTTPURLResponse?
    private var moveError: Error?
    private var cancelled = false
    private var onProgress: (@Sendable (Int64, Int64?) -> Void)?

    /// Segment form: only the received count matters, the total is known.
    func download(_ request: URLRequest, onProgress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, HTTPURLResponse?) {
        try await download(request) { received, _ in onProgress(received) }
    }

    func download(_ request: URLRequest,
                  onProgress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, HTTPURLResponse?) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let configuration = URLSessionConfiguration.ephemeral
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.httpMaximumConnectionsPerHost = 1
                // A server silent this long will not send the file.
                configuration.timeoutIntervalForRequest = StreamAttempts.noDataTimeout
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                lock.lock()
                self.continuation = continuation
                self.onProgress = onProgress
                self.session = session
                self.selfRetain = self
                let task = session.downloadTask(with: request)
                self.task = task
                let alreadyCancelled = cancelled
                lock.unlock()
                if alreadyCancelled { task.cancel() } else { task.resume() }
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            lock.lock()
            cancelled = true
            let task = self.task
            lock.unlock()
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let onProgress = self.onProgress
        lock.unlock()
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        lock.lock()
        response = downloadTask.response as? HTTPURLResponse
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            movedFile = destination
        } catch {
            moveError = error
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let movedFile = self.movedFile
        let response = self.response ?? (task.response as? HTTPURLResponse)
        let moveError = self.moveError
        self.session = nil
        self.selfRetain = nil
        lock.unlock()
        guard let continuation else { return }
        if let error {
            if let movedFile { try? FileManager.default.removeItem(at: movedFile) }
            continuation.resume(throwing: error)
        } else if let moveError {
            continuation.resume(throwing: moveError)
        } else if let movedFile {
            continuation.resume(returning: (movedFile, response))
        } else {
            continuation.resume(throwing: URLError(.unknown))
        }
    }
}
