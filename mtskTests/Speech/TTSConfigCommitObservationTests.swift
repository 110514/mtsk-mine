import Combine
import Foundation
import Testing
@testable import mtsk

/// PR-23（C01–C03 观测基线）：只加观测测试，不改生产代码。
/// 分开统计设置保存 / 本书角色通知 / 配置提交 / `switchProfile` 调用 / 实际播放各几次，
/// 并实测「设置页保存 + 导演策略刷新」与「用系统语音继续」两条路径是否重复切换、重复出声。
/// 口径：暂停态每次 `switchProfile` 恰好取一次 provider；重置 = `.resetPlayback`；实际播放 = `.play`（被取消的在途合成不计）。
@Suite("PR-23 配置提交与角色切换观测", .serialized)
struct TTSConfigCommitObservationTests {

    private struct FixtureFailure: Error {}

    private final class FactoryLog: @unchecked Sendable {
        private let lock = NSLock()
        private var countValue = 0
        func record() { lock.withLock { countValue += 1 } }
        var count: Int { lock.withLock { countValue } }
        func reset() { lock.withLock { countValue = 0 } }
    }

    private final class RoleNoticeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var bookIDs: [String] = []
        func record(_ bookID: String) { lock.withLock { bookIDs.append(bookID) } }
        var all: [String] { lock.withLock { bookIDs } }
    }

    @MainActor
    private final class StoreBox { weak var store: TTSProfileStore? }

    @MainActor
    private final class Harness {
        let temp: TTSRefactorFixtures.TemporaryUserDefaults
        let cache: TTSRefactorFixtures.TemporaryAudioCache
        let controller: RecordingPlaybackController
        let roleStore: SpeechRoleStore
        let credentials: TTSRefactorFixtures.InMemoryCredentialStore
        let providerLog: FactoryLog
        let audioProvider: ControlledTTSProvider
        let systemProvider: ControlledTTSProvider
        let source: ControlledChapterSource
        let session: ReadAloudSessionStore
        let store: TTSProfileStore
        let audioA: TTSProviderProfile
        let audioB: TTSProviderProfile
        let roleNotices: RoleNoticeLog
        private var roleSubscription: AnyCancellable?
        private let previousPrefetch: Bool
        init() throws {
            guard let temp = TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr23-config") else {
                throw FixtureFailure()
            }
            let cache = TTSRefactorFixtures.makeTemporaryAudioCache()
            let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
            let roleStore = SpeechRoleStore(defaults: temp.defaults)
            let consentStore = CloudTTSConsentStore(defaults: temp.defaults)
            let quota = TTSRefactorFixtures.makeQuotaStore(defaults: temp.defaults, secureStore: credentials)
            let gate = TTSRefactorFixtures.makePremiumGate(unlocked: true, defaults: temp.defaults)

            var audioA = TTSProviderProfile.defaultOpenAI
            audioA.name = "PR-23 音频 A"
            var audioB = TTSProviderProfile.defaultMiniMax
            audioB.name = "PR-23 音频 B"
            TTSRefactorFixtures.fillRequiredCredentials(for: audioA, value: "fixture-key-a", in: credentials)
            TTSRefactorFixtures.fillRequiredCredentials(for: audioB, value: "fixture-key-b", in: credentials)
            consentStore.grant(for: audioA)
            consentStore.grant(for: audioB)
            let seeded: [TTSProviderProfile] = [.defaultSystem, audioA, audioB]
            temp.defaults.set(try JSONEncoder().encode(seeded), forKey: "com.mtsk.tts.profiles.v2")
            temp.defaults.set(audioA.id.uuidString, forKey: "com.mtsk.tts.active_profile_id.v2")
            temp.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
            temp.defaults.set(true, forKey: "com.mtsk.tts.legacy_speech_migrated.v1")

            let audio = TTSAudioArtifact(audioData: TTSRefactorFixtures.silentWAVData(durationSeconds: 0.2), format: .mp3, duration: 0.2)
            let audioProvider = ControlledTTSProvider(kind: .openAICompatible, responder: { _ in .audio(audio) })
            let systemProvider = ControlledTTSProvider(kind: .system, responder: { request in
                .system(text: request.text, voiceIdentifier: request.voice ?? "zh-CN", speed: 1.0, pitch: 1.0)
            })
            let providerLog = FactoryLog()
            let roleNotices = RoleNoticeLog()
            let storeBox = StoreBox()
            let controller = RecordingPlaybackController()
            let source = ControlledChapterSource(chapters: TTSRefactorFixtures.BookA.chapters)
            let session = ReadAloudSessionStore(
                playbackController: controller,
                playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
                roleStore: roleStore,
                officialGateway: OfficialReaderSpeechGateway(
                    loadConfig: { throw OfficialReaderSpeechError.configurationUnavailable },
                    loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
                    send: { _ in throw URLError(.badURL) }),
                audioCache: cache.cache,
                quotaStore: quota,
                premiumGateProvider: { gate },
                directorFeatureFlagProvider: { .disabled },
                providerFactory: { profile in providerLog.record(); return profile.kind == .system ? systemProvider : audioProvider },
                officialServiceConfiguredProvider: { false },
                profilesProvider: { storeBox.store?.profiles ?? seeded },
                secureStore: credentials,
                consentStore: consentStore
            )
            let store = TTSProfileStore(
                defaults: temp.defaults,
                session: session,
                premiumGateProvider: { gate },
                secureStore: credentials,
                consentStore: consentStore,
                officialServiceConfiguredProvider: { false }
            )
            storeBox.store = store
            let previousPrefetch = TTSProfileStore.shared.enablePrefetch
            TTSProfileStore.shared.enablePrefetch = false

            self.temp = temp
            self.cache = cache
            self.controller = controller
            self.roleStore = roleStore
            self.credentials = credentials
            self.providerLog = providerLog
            self.audioProvider = audioProvider
            self.systemProvider = systemProvider
            self.source = source
            self.session = session
            self.store = store
            self.audioA = audioA
            self.audioB = audioB
            self.roleNotices = roleNotices
            self.previousPrefetch = previousPrefetch
            self.roleSubscription = roleStore.changes.sink { [roleNotices] bookID in roleNotices.record(bookID) }
        }

        /// 以音频配置 A 播放末章（单段单句，不触发正文/音频预取），进入 `.playing` 后清零记录。
        func startPlayingAudioA() async {
            let chapter = TTSRefactorFixtures.BookA.chapters[2]
            session.startFromSource(
                context: TTSRefactorFixtures.BookA.context, source: source, startChapterIndex: 2,
                initialTitle: chapter.title, initialText: chapter.text,
                voiceProfile: audioA, singleVoiceOnly: true)
            await waitUntil("音频 A 进入播放") { self.session.phase == .playing }
            clearRecordings()
        }

        func clearRecordings() {
            controller.resetRecording(); providerLog.reset()
            audioProvider.resetRecordings(); systemProvider.resetRecordings()
        }

        func waitUntil(_ description: String, timeout: TimeInterval = 5.0, _ condition: @escaping @MainActor () -> Bool) async {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            Issue.record("等待超时：\(description)")
        }

        var resetCount: Int { controller.events.filter { $0 == .resetPlayback }.count }

        var playedSources: [RecordingPlaybackController.PlayedSource] {
            controller.events.compactMap { event in
                if case .play(let source, _, _) = event { return source }
                return nil
            }
        }

        var playCount: Int { playedSources.count }

        var systemPlayCount: Int {
            playedSources.filter { source in
                if case .system = source { return true }
                return false
            }.count
        }

        func cleanup() { TTSProfileStore.shared.enablePrefetch = previousPrefetch; cache.cleanup(); temp.cleanup() }
    }

    @MainActor
    @Test func selectingSameActiveProfileDedupsToSingleSwitchWithoutReplay() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        await harness.startPlayingAudioA()
        harness.session.pause(); harness.clearRecordings()
        harness.store.selectProfile(harness.audioA)
        #expect(harness.session.activeProfile.id == harness.audioA.id)
        #expect(harness.providerLog.count == 1) // 1 次 switchProfile（同值去重分支仍同步 provider）
        #expect(harness.resetCount == 0)
        #expect(harness.playCount == 0)
        #expect(harness.roleNotices.all.isEmpty)
        harness.session.stop()
    }

    @MainActor
    @Test func selectingDifferentProfilePausedSwitchesOnceAndPlaysOnceOnResume() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        await harness.startPlayingAudioA()
        harness.session.pause(); harness.clearRecordings()
        harness.store.selectProfile(harness.audioB)
        #expect(harness.session.activeProfile.id == harness.audioB.id)
        #expect(harness.providerLog.count == 1) // 1 次完整 switchProfile；暂停态不触发起播
        #expect(harness.resetCount == 1)
        #expect(harness.playCount == 0)
        #expect(harness.session.phase == .paused)
        harness.session.resume()
        await harness.waitUntil("暂停切配置后恢复起播") { harness.playCount == 1 && harness.session.phase == .playing }
        #expect(harness.resetCount == 1)
        #expect(harness.playCount == 1)
        #expect(harness.providerLog.count == 2) // 1 次 switchProfile + 1 次起播取 provider
        #expect(harness.roleNotices.all.isEmpty)
        harness.session.stop()
    }

    @MainActor
    @Test func settingsDraftCommitPausedForcesSingleSwitchAndSinglePlaybackOnResume() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        await harness.startPlayingAudioA()
        harness.session.pause(); harness.clearRecordings()
        try harness.store.commitSettingsDraft(TTSProfileStore.SettingsDraft(
            kind: .openAICompatible,
            endpoint: harness.audioA.endpoint,
            model: "tts-1-observed",
            voice: harness.audioA.voice,
            credentials: ["apiKey": "fixture-observed-key"]
        ), secureStore: harness.credentials)
        #expect(harness.store.activeProfile.model == "tts-1-observed")
        #expect(harness.providerLog.count == 1) // 1 次配置提交 → 1 次强制 switchProfile
        #expect(harness.resetCount == 1)
        #expect(harness.playCount == 0)
        #expect(harness.roleNotices.all.isEmpty)
        harness.session.resume()
        await harness.waitUntil("设置保存后恢复起播") { harness.playCount == 1 && harness.session.phase == .playing }
        #expect(harness.resetCount == 1)
        #expect(harness.playCount == 1)
        harness.session.stop()
    }

    @MainActor
    @Test func settingsSaveWithDirectorPolicyChangeSwitchesTwiceButPlaysOnlyOnce() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        await harness.startPlayingAudioA()
        // 与真实 TTSConfigSettingsView.saveDraft() 同序：commitSettingsDraft 返回后无 await，立即调 commitPlaybackPreferences(forceSessionReloadIfPolicyChanged: true)。
        try harness.store.commitSettingsDraft(TTSProfileStore.SettingsDraft(
            kind: .openAICompatible,
            endpoint: harness.audioA.endpoint,
            model: "tts-1-observed-policy",
            voice: harness.audioA.voice,
            credentials: ["apiKey": "fixture-observed-key"]
        ), secureStore: harness.credentials)
        #expect(harness.resetCount == 1) // commitSettingsDraft 的 defer 已同步强制切换 1 次
        #expect(harness.playCount == 0); #expect(harness.session.phase == .preparing)
        // 导演策略变化 && 会话有内容 && phase != .idle：与视图层同一条件，立即再强制切换一次。
        if !harness.session.segments.isEmpty, harness.session.phase != .idle {
            harness.session.switchProfile(harness.store.activeProfile, forceReconfigure: true)
        }
        // 同步返回时：2 次强制切换 / 2 次重置，但尚无真实起播（第一次在途合成已被第二次切换取消）。
        #expect(harness.resetCount == 2)
        #expect(harness.playCount == 0); #expect(harness.session.phase == .preparing)
        await harness.waitUntil("仅最终代际起播") { harness.playCount >= 1 && harness.session.phase == .playing }
        #expect(harness.playCount == 1) // 实际只起播 1 次（旧代际被取消，迟到结果不补播）
        try? await Task.sleep(nanoseconds: 150_000_000)
        #expect(harness.playCount == 1)
        #expect(harness.roleNotices.all.isEmpty)
        harness.session.stop()
    }

    @MainActor
    @Test func systemVoiceContinuePathCountsOneRoleNoticeTwoSwitchesThreeResetsOnePlayback() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        await harness.startPlayingAudioA()
        harness.clearRecordings()
        let system = try #require(harness.store.profiles.first { $0.kind == .system })
        // 生产 switchToSystemVoiceAndContinue() 硬编码 TTSProfileStore.shared，测试用注入实例按同顺序重放：
        // ① 角色改单音色系统语音（通知 1 次）→ ② selectProfile → 观察器 sync → ③ 显式强制 switchProfile → ④ resume()。
        try harness.roleStore.selectSingleVoice(system, for: TTSRefactorFixtures.BookA.bookID)
        harness.store.selectProfile(system)
        harness.session.switchProfile(system, forceReconfigure: true)
        if harness.session.phase != .playing { harness.session.resume() }
        // 同步返回时：角色通知 1 次；3 次重置（角色刷新 1 + switchProfile 2）；尚无真实起播。
        #expect(harness.roleNotices.all == [TTSRefactorFixtures.BookA.bookID])
        #expect(harness.resetCount == 3)
        #expect(harness.playCount == 0)
        #expect(harness.session.phase == .preparing)
        await harness.waitUntil("最终由系统语音起播") { harness.playCount >= 1 && harness.session.phase == .playing }
        #expect(harness.playCount == 1)
        #expect(harness.systemPlayCount == 1)
        #expect(harness.session.activeProfile.kind == .system)
        #expect(harness.store.activeProfileID == system.id)
        let saved = harness.roleStore.configuration(for: TTSRefactorFixtures.BookA.bookID)
        #expect(saved.singleProfileID == system.id)
        #expect(saved.listeningMode == .single)
        harness.session.stop()
    }
}
