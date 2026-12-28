//
//  ReaderNetworkRecovery.swift
//  Aidoku
//
//  Automatic connection-pool recovery, per-request timeouts, and WASM source
//  restart helpers to prevent long reading sessions from stalling image loads.
//

import AidokuRunner
import Foundation
import Nuke

enum ReaderNetworkTimeoutError: Error {
    case timedOut
}

actor ReaderNetworkRecovery {
    static let shared = ReaderNetworkRecovery()

    /// Dedicated URLSession for source interpreter HTTP calls with bounded timeouts,
    /// avoiding URLSession.shared's 7-day resource timeout that can wedge connections.
    static let sourceSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 8
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private var consecutiveHostFailures: [String: Int] = [:]
    private var lastSessionResetAt: Date = .distantPast
    private var lastSourceRestartAt: [String: Date] = [:]
    private var activeChapterPageListFetches = 0

    private static let sessionResetCooldown: TimeInterval = 12
    private static let sourceRestartCooldown: TimeInterval = 15

    func beginChapterPageListFetch() {
        activeChapterPageListFetches += 1
    }

    func endChapterPageListFetch() {
        activeChapterPageListFetches = max(activeChapterPageListFetches - 1, 0)
    }

    func recordImageSuccess(host: String?) {
        guard let host = host?.lowercased(), !host.isEmpty else { return }
        consecutiveHostFailures[host] = 0
    }

    func recordImageFailure(
        host: String?,
        source: AidokuRunner.Source?,
        isTimeoutOrNetwork: Bool,
        forceSessionReset: Bool = false
    ) async {
        let normalizedHost = host?.lowercased() ?? "*"
        let failureCount: Int
        if isTimeoutOrNetwork || forceSessionReset {
            failureCount = (consecutiveHostFailures[normalizedHost] ?? 0) + 1
            consecutiveHostFailures[normalizedHost] = failureCount
        } else {
            failureCount = 0
        }

        let now = Date()
        let shouldResetSession = (forceSessionReset || failureCount >= 2)
            && now.timeIntervalSince(lastSessionResetAt) >= Self.sessionResetCooldown

        if shouldResetSession {
            lastSessionResetAt = now
            consecutiveHostFailures.removeAll()
            LogManager.logger.warn("Resetting reader image session after repeated image load failures (\(normalizedHost))")
            await Self.resetImagePipelineSession()
        }

        if let source, failureCount >= 4, activeChapterPageListFetches == 0 {
            await recoverSourceIfNeeded(source)
        }
    }

    func recoverSourceIfNeeded(_ source: AidokuRunner.Source, allowDuringPageListFetch: Bool = false) async {
        guard allowDuringPageListFetch || activeChapterPageListFetches == 0 else {
            return
        }
        let now = Date()
        if let last = lastSourceRestartAt[source.key], now.timeIntervalSince(last) < Self.sourceRestartCooldown {
            return
        }
        lastSourceRestartAt[source.key] = now
        LogManager.logger.warn("Restarting stalled source runner: \(source.key)")
        await Self.resetURLSession(Self.sourceSession)
        try? await source.restart()
    }

    static func resetImagePipelineSession() async {
        if let dataLoader = ImagePipeline.shared.configuration.dataLoader as? DataLoader {
            await resetURLSession(dataLoader.session)
        }
    }

    static func resetActiveSessions() async {
        await resetImagePipelineSession()
        await resetURLSession(sourceSession)
    }

    private static func resetURLSession(_ session: URLSession) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.reset {
                continuation.resume()
            }
        }
    }

    static func isRecoverableNetworkError(_ error: Error) -> Bool {
        if error is ReaderNetworkTimeoutError {
            return true
        }
        if let urlError = error as? URLError {
            switch urlError.code {
                case .timedOut,
                     .networkConnectionLost,
                     .notConnectedToInternet,
                     .cannotConnectToHost,
                     .cannotFindHost,
                     .dnsLookupFailed,
                     .secureConnectionFailed,
                     .cannotLoadFromNetwork,
                     .badServerResponse:
                    return true
                default:
                    return false
            }
        }
        if
            let pipelineError = error as? ImagePipeline.Error,
            case let .dataLoadingFailed(underlying) = pipelineError
        {
            return isRecoverableNetworkError(underlying)
        }
        return false
    }

    static func withTimeout<T: Sendable>(
        nanoseconds: UInt64,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: nanoseconds)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    static func awaitImageResponse(
        _ task: ImageTask,
        timeoutNanoseconds: UInt64
    ) async throws -> ImageResponse {
        try await withThrowingTaskGroup(of: ImageResponse.self) { group in
            group.addTask {
                try await task.response
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                task.cancel()
                throw ReaderNetworkTimeoutError.timedOut
            }
            do {
                guard let response = try await group.next() else {
                    task.cancel()
                    throw ReaderNetworkTimeoutError.timedOut
                }
                group.cancelAll()
                return response
            } catch {
                task.cancel()
                group.cancelAll()
                throw error
            }
        }
    }
}
