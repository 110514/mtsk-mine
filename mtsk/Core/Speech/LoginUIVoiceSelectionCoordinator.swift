//
//  LoginUIVoiceSelectionCoordinator.swift
//  mtsk
//
//  语音包 loginUi 音色切换的进程级串行队列：同一语音包同时只执行一个切换动作，
//  快速连续选择按顺序执行（最后一次选择生效）；不同语音包互不阻塞。
//

import Foundation

final class LoginUIVoiceSelectionCoordinator: @unchecked Sendable {
    static let shared = LoginUIVoiceSelectionCoordinator()

    private let lock = NSLock()
    private var tails: [UUID: Task<Void, Error>] = [:]

    /// 把一次音色切换追加到指定语音包的串行队列末尾。
    /// 前一个切换失败不会阻断后一个；返回的 Task 可 await 结果或取消等待。
    @discardableResult
    func enqueue(
        profileID: UUID,
        operation: @escaping @Sendable () async throws -> Void
    ) -> Task<Void, Error> {
        lock.lock()
        let previous = tails[profileID]
        let task = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            try await operation()
        }
        tails[profileID] = task
        lock.unlock()
        return task
    }

    /// 等待指定语音包当前排队的切换全部收尾。
    func waitForIdle(profileID: UUID) async {
        let tail = lock.withLock { tails[profileID] }
        _ = await tail?.result
    }
}
