import Foundation
import UIKit
@testable import mtsk

// PR-00：TTS 重构用的可控测试替身。
// 只用于测试目标，不提供生产默认实现；所有替身都记录“被调用了什么”，
// 让后续用例能断言请求次数、命令顺序与写入次数，而不是只看最终界面。

// MARK: - 合成服务替身

/// 可控的 TTS Provider：记录每一次合成请求，并按注入的响应返回音频或系统语音。
final class ControlledTTSProvider: TTSProvider, @unchecked Sendable {
    typealias Responder = @Sendable (TTSSynthesisRequest) async throws -> TTSSynthesisOutput

    let id: String
    let displayName: String
    let kind: TTSProviderKind
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    private let lock = NSLock()
    private let responder: Responder
    private let voicesResult: [TTSVoice]
    private var _requests: [TTSSynthesisRequest] = []
    private var _connectionTestCount = 0
    private var _voiceRequestCount = 0

    init(
        id: String = "fixture-provider",
        displayName: String = "测试 Provider",
        kind: TTSProviderKind = .mimo,
        capabilities: TTSProviderCapabilities = TTSProviderCapabilities(),
        credentialSchema: [TTSCredentialDescriptor]? = nil,
        voices: [TTSVoice] = [],
        responder: Responder? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.capabilities = capabilities
        self.credentialSchema = credentialSchema ?? kind.defaultCredentialSchema
        self.voicesResult = voices
        self.responder = responder ?? { _ -> TTSSynthesisOutput in
            .audio(TTSAudioArtifact(
                audioData: TTSRefactorFixtures.silentWAVData(),
                format: .wav,
                duration: 0.2
            ))
        }
    }

    var requests: [TTSSynthesisRequest] {
        lock.withLock { _requests }
    }

    var synthesisCount: Int {
        lock.withLock { _requests.count }
    }

    var connectionTestCount: Int {
        lock.withLock { _connectionTestCount }
    }

    var voiceRequestCount: Int {
        lock.withLock { _voiceRequestCount }
    }

    func resetRecordings() {
        lock.withLock {
            _requests = []
            _connectionTestCount = 0
            _voiceRequestCount = 0
        }
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        lock.withLock { _requests.append(request) }
        return try await responder(request)
    }

    func testConnection() async throws {
        lock.withLock { _connectionTestCount += 1 }
    }

    func voices() async throws -> [TTSVoice] {
        lock.withLock { _voiceRequestCount += 1 }
        return voicesResult
    }
}

// MARK: - 章节源替身

/// 可控章节源：按索引返回固定章节，可让指定章节挂起或失败。
final class ControlledChapterSource: ReadAloudChapterSource, @unchecked Sendable {
    enum Request: Equatable, Sendable {
        case chapter(index: Int)
        case next(after: Int)
        case previous(before: Int)
    }

    private let lock = NSLock()
    private let chapters: [Int: ReadAloudChapter]
    private var _requests: [Request] = []
    private var failures: [Int: any Error] = [:]
    private var held: Set<Int> = []
    private var waiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(chapters: [ReadAloudChapter]) {
        var map: [Int: ReadAloudChapter] = [:]
        for chapter in chapters {
            map[chapter.index] = chapter
        }
        self.chapters = map
    }

    var requests: [Request] {
        lock.withLock { _requests }
    }

    var chapterList: [(index: Int, title: String)] {
        lock.withLock {
            chapters.values
                .sorted { $0.index < $1.index }
                .map { ($0.index, $0.title) }
        }
    }

    /// 在该章节请求进入后挂起，直到调用 `release`。须在发起请求前调用。
    func hold(_ index: Int) {
        lock.withLock { _ = held.insert(index) }
    }

    func release(_ index: Int) {
        let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
            held.remove(index)
            return waiters.removeValue(forKey: index) ?? []
        }
        for continuation in pending {
            continuation.resume()
        }
    }

    func fail(_ index: Int, with error: any Error) {
        lock.withLock { failures[index] = error }
    }

    func clearFailure(_ index: Int) {
        lock.withLock { _ = failures.removeValue(forKey: index) }
    }

    private func record(_ request: Request) {
        lock.withLock { _requests.append(request) }
    }

    private func waitIfHeld(_ index: Int) async {
        let isHeld = lock.withLock { held.contains(index) }
        guard isHeld else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumeImmediately = false
            lock.lock()
            if held.contains(index) {
                waiters[index, default: []].append(continuation)
            } else {
                resumeImmediately = true
            }
            lock.unlock()
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    private func load(_ index: Int, request: Request) async throws -> ReadAloudChapter? {
        record(request)
        await waitIfHeld(index)
        let failure: (any Error)? = lock.withLock { failures[index] }
        if let failure {
            throw failure
        }
        return lock.withLock { chapters[index] }
    }

    func chapter(at index: Int) async throws -> ReadAloudChapter? {
        try await load(index, request: .chapter(index: index))
    }

    func nextReadableChapter(after index: Int) async throws -> ReadAloudChapter? {
        let nextIndex: Int? = lock.withLock {
            chapters.keys.filter { $0 > index }.min()
        }
        guard let nextIndex else {
            record(.next(after: index))
            return nil
        }
        return try await load(nextIndex, request: .next(after: index))
    }

    func previousReadableChapter(before index: Int) async throws -> ReadAloudChapter? {
        let previousIndex: Int? = lock.withLock {
            chapters.keys.filter { $0 < index }.max()
        }
        guard let previousIndex else {
            record(.previous(before: index))
            return nil
        }
        return try await load(previousIndex, request: .previous(before: index))
    }
}

// MARK: - 进度仓库替身

/// 内存版听书进度仓库，行为对齐 `SQLiteReadAloudProgressRepository`：
/// 墓碑期间丢弃写入、旧时间快照不覆盖更新的快照、删除不自动清墓碑。
actor InMemoryReadAloudProgressRepository: ReadAloudProgressRepositoryProtocol {
    enum Event: Equatable, Sendable {
        case fetch(bookID: String)
        case save(ReadAloudProgressEntry)
        case remove(bookID: String)
        case retire(bookID: String)
        case revive(bookID: String)
    }

    private(set) var entries: [String: ReadAloudProgressEntry] = [:]
    private(set) var events: [Event] = []
    private var tombstones: Set<String> = []
    private var nextSaveError: (any Error)?
    private var savesBlocked = false
    private var blockedSaveWaiters: [CheckedContinuation<Void, Never>] = []

    func fetch(bookID: String) async throws -> ReadAloudProgressEntry? {
        events.append(.fetch(bookID: bookID))
        return entries[bookID]
    }

    func save(_ entry: ReadAloudProgressEntry) async throws {
        events.append(.save(entry))
        await waitForSaveGate()
        if let error = nextSaveError {
            nextSaveError = nil
            throw error
        }
        guard !tombstones.contains(entry.bookID) else { return }
        if let existing = entries[entry.bookID], entry.updatedAt < existing.updatedAt {
            return
        }
        entries[entry.bookID] = entry
    }

    func remove(bookID: String) async throws {
        events.append(.remove(bookID: bookID))
        entries.removeValue(forKey: bookID)
    }

    func retire(bookID: String) async throws {
        events.append(.retire(bookID: bookID))
        tombstones.insert(bookID)
    }

    func revive(bookID: String) async throws {
        events.append(.revive(bookID: bookID))
        tombstones.remove(bookID)
    }

    /// 让下一次保存失败一次，之后恢复成功。
    func failNextSave(with error: any Error) {
        nextSaveError = error
    }

    /// 阻塞保存（模拟磁盘慢写入），直到 `unblockSaves`。
    func blockSaves() {
        savesBlocked = true
    }

    func unblockSaves() {
        savesBlocked = false
        let pending = blockedSaveWaiters
        blockedSaveWaiters = []
        for continuation in pending {
            continuation.resume()
        }
    }

    var savedSnapshots: [ReadAloudProgressEntry] {
        entries.values.sorted { $0.updatedAt < $1.updatedAt }
    }

    private func waitForSaveGate() async {
        guard savesBlocked else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if savesBlocked {
                blockedSaveWaiters.append(continuation)
            } else {
                continuation.resume()
            }
        }
    }
}

// MARK: - 播放控制器替身

/// 可控播放控制器：记录播放命令与来源，不启动系统语音或音频会话。
/// 系统事件与远程命令通过 `emit*` 显式驱动，便于按固定顺序断言。
@MainActor
final class RecordingPlaybackController: AudioPlaybackControlling {
    enum PlayedSource: Equatable, Sendable {
        case system(text: String, voiceIdentifier: String, speed: Double, pitch: Double)
        case audio(duration: TimeInterval?, hasFileURL: Bool)
    }

    enum Event: Equatable, Sendable {
        case prepareSystemVoice
        case play(source: PlayedSource, rate: Float, systemBaseOffset: Int)
        case syncQueue([QueuedAudioSegment])
        case resume
        case pause
        case stop
        case resetPlayback
        case seek(TimeInterval)
        case setRate(Float)
        case clearNowPlaying
        case updateNowPlaying(title: String, chapterTitle: String)
    }

    private(set) var isPlaying: Bool = false
    private(set) var isSystemSpeech: Bool = false
    private(set) var systemSpeechBaseOffset: Int = 0
    var supportsTimeSeek: Bool = true
    var hasSeekableAudio: Bool = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    var onPlaybackStateChanged: ((Bool) -> Void)?
    var onPlaybackFinished: (() -> Void)?
    var onPlaybackError: ((Error) -> Void)?
    var onPlaybackPausedExternally: (() -> Void)?
    var onPlaybackShouldResumeExternally: (() -> Void)?
    var onSystemSpeechRange: ((NSRange) -> Void)?
    var onRemoteCommand: ((AudioPlaybackRemoteCommand) -> Void)?
    var onQueuedSegmentAdvanced: ((String, TimeInterval) -> Void)?

    private(set) var events: [Event] = []
    private(set) var sentRemoteCommands: [AudioPlaybackRemoteCommand] = []

    /// 测试注入：准备系统语音时抛出一次错误。
    var prepareSystemVoiceError: (any Error)?
    /// 测试注入：`play` 记录事件后抛出一次错误。
    var playError: (any Error)?

    func resetRecording() {
        events = []
        sentRemoteCommands = []
    }

    func prepareSystemVoice() async throws {
        events.append(.prepareSystemVoice)
        if let error = prepareSystemVoiceError {
            prepareSystemVoiceError = nil
            throw error
        }
    }

    func play(source: TTSSynthesisOutput, rate: Float, systemBaseOffset: Int) throws {
        let played: PlayedSource
        switch source {
        case .system(let text, let voiceIdentifier, let speed, let pitch):
            played = .system(text: text, voiceIdentifier: voiceIdentifier, speed: speed, pitch: pitch)
            isSystemSpeech = true
            hasSeekableAudio = false
            duration = 0
        case .audio(let artifact):
            played = .audio(duration: artifact.duration, hasFileURL: artifact.fileURL != nil)
            isSystemSpeech = false
            hasSeekableAudio = artifact.fileURL != nil
            duration = artifact.duration ?? 0
        }
        currentTime = 0
        self.systemSpeechBaseOffset = max(systemBaseOffset, 0)
        events.append(.play(source: played, rate: rate, systemBaseOffset: systemBaseOffset))
        if let error = playError {
            playError = nil
            throw error
        }
        isPlaying = true
    }

    func syncQueuedAudioFiles(_ upcoming: [QueuedAudioSegment]) {
        events.append(.syncQueue(upcoming))
    }

    func resume() {
        events.append(.resume)
        isPlaying = true
    }

    func pause() {
        events.append(.pause)
        isPlaying = false
    }

    func stop() {
        events.append(.stop)
        isPlaying = false
        isSystemSpeech = false
        currentTime = 0
    }

    func resetPlayback() {
        events.append(.resetPlayback)
        isPlaying = false
        isSystemSpeech = false
        hasSeekableAudio = false
        currentTime = 0
        duration = 0
        systemSpeechBaseOffset = 0
    }

    func seek(to position: TimeInterval) {
        events.append(.seek(position))
        currentTime = position
    }

    func setRate(_ rate: Float) {
        events.append(.setRate(rate))
    }

    func clearNowPlaying() {
        events.append(.clearNowPlaying)
    }

    func updateNowPlaying(
        title: String,
        author: String,
        chapterTitle: String,
        coverImage: UIImage?,
        elapsedOverride: TimeInterval?,
        durationOverride: TimeInterval?
    ) {
        events.append(.updateNowPlaying(title: title, chapterTitle: chapterTitle))
    }

    // MARK: - 系统事件驱动

    func emitFinished() {
        isPlaying = false
        onPlaybackFinished?()
    }

    func emitError(_ error: Error) {
        onPlaybackError?(error)
    }

    func emitPausedExternally() {
        isPlaying = false
        onPlaybackPausedExternally?()
    }

    func emitShouldResumeExternally() {
        onPlaybackShouldResumeExternally?()
    }

    func emitSystemSpeechRange(_ range: NSRange) {
        onSystemSpeechRange?(range)
    }

    func emitQueuedAdvance(segmentID: String, time: TimeInterval) {
        onQueuedSegmentAdvanced?(segmentID, time)
    }

    func sendRemoteCommand(_ command: AudioPlaybackRemoteCommand) {
        sentRemoteCommands.append(command)
        onRemoteCommand?(command)
    }
}
