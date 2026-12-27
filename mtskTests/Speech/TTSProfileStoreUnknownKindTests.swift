import Foundation
import Testing
@testable import mtsk

/// 新版本写入未知 TTSProviderKind 后旧版本读取：
/// 逐条解码跳过未知条目、保留已知配置；解码失败 / 有条目被跳过时不覆写磁盘原文。
@Suite("TTS profile store unknown kind tolerance", .serialized)
struct TTSProfileStoreUnknownKindTests {

    private final class InMemoryCredentialStore: SecureCredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Data] = [:]

        func data(for account: String) -> Data? {
            lock.withLock { storage[account] }
        }

        func save(_ data: Data, for account: String, accessibility: SecureCredentialAccessibility) -> Bool {
            lock.withLock { storage[account] = data }
            return true
        }

        func remove(account: String) -> Bool {
            lock.withLock { storage.removeValue(forKey: account) }
            return true
        }
    }

    private static let profilesKey = "com.mtsk.tts.profiles.v2"

    @MainActor
    private func makeStore(defaults: UserDefaults, credentials: InMemoryCredentialStore) -> TTSProfileStore {
        let consentStore = CloudTTSConsentStore(defaults: defaults)
        let session = ReadAloudSessionStore(
            officialServiceConfiguredProvider: { false },
            profilesProvider: { [] },
            secureStore: credentials,
            consentStore: consentStore
        )
        return TTSProfileStore(
            defaults: defaults,
            session: session,
            premiumGateProvider: { nil },
            secureStore: credentials,
            consentStore: consentStore,
            officialServiceConfiguredProvider: { false }
        )
    }

    /// 把已编码的 profile 数组解成可改写的 JSON 对象数组，便于塞入未知 kind 条目。
    private func profileObjects(_ profiles: [TTSProviderProfile]) throws -> [[String: Any]] {
        let data = try JSONEncoder().encode(profiles)
        return try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    @MainActor
    @Test func unknownKindEntryIsSkippedWhileKnownProfilesSurvive() throws {
        let suite = "tts-unknown-kind-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = InMemoryCredentialStore()

        var customMiMo = TTSProviderProfile.defaultMiMo
        customMiMo.name = "我的 MiMo"
        #expect(customMiMo.saveCredential("custom-key", for: "apiKey", to: credentials))

        var objects = try profileObjects([.defaultSystem, customMiMo])
        var future = try #require(objects.first)
        future["id"] = UUID().uuidString
        future["kind"] = "futureProvider"
        future["name"] = "未来语音"
        objects.append(future)
        let rawData = try JSONSerialization.data(withJSONObject: objects)
        defaults.set(rawData, forKey: Self.profilesKey)

        let store = makeStore(defaults: defaults, credentials: credentials)

        // 已知条目保留（含用户改过的 MiMo 配置）；未知 kind 条目被跳过，不拖垮整份配置。
        #expect(store.profiles.contains(where: { $0.id == customMiMo.id && $0.name == "我的 MiMo" }))
        #expect(store.profiles.contains(where: { $0.kind == .system }))
        #expect(!store.profiles.contains(where: { $0.name == "未来语音" }))
        #expect(!store.profiles.contains(where: { $0.id.uuidString == (future["id"] as? String) }))

        // 磁盘原文保留：未知条目没有被旧版本覆盖掉，升级回新版本还能读回来。
        let onDiskData = try #require(defaults.data(forKey: Self.profilesKey))
        let onDisk = try #require(JSONSerialization.jsonObject(with: onDiskData) as? [[String: Any]])
        #expect(onDisk.contains(where: { ($0["kind"] as? String) == "futureProvider" }))
        #expect(onDisk.count == objects.count)
    }

    @MainActor
    @Test func allUnknownKindsStillSeedInMemoryAndKeepDisk() throws {
        let suite = "tts-all-unknown-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = InMemoryCredentialStore()

        var objects = try profileObjects([.defaultSystem])
        objects[0]["id"] = UUID().uuidString
        objects[0]["kind"] = "futureProvider"
        objects[0]["name"] = "未来语音"
        let rawData = try JSONSerialization.data(withJSONObject: objects)
        defaults.set(rawData, forKey: Self.profilesKey)

        let store = makeStore(defaults: defaults, credentials: credentials)

        // 全部条目未知：内存用内置预设兜底，磁盘原文不被默认预设覆盖。
        #expect(store.profiles.contains(where: { $0.kind == .system }))
        #expect(!store.profiles.contains(where: { $0.name == "未来语音" }))
        #expect(defaults.data(forKey: Self.profilesKey) == rawData)
    }

    @MainActor
    @Test func unreadableStoredProfilesFallBackInMemoryWithoutOverwritingDisk() throws {
        let suite = "tts-unreadable-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = InMemoryCredentialStore()

        let garbage = Data("{not-json".utf8)
        defaults.set(garbage, forKey: Self.profilesKey)

        let store = makeStore(defaults: defaults, credentials: credentials)

        // 整份数据损坏：内存回落内置预设可用，磁盘原文保持不变，便于恢复 / 诊断。
        #expect(store.profiles.contains(where: { $0.kind == .system }))
        #expect(defaults.data(forKey: Self.profilesKey) == garbage)
    }
}
