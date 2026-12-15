//
//  IllnessScriptDownloader.swift
//  Rounds
//
//  Downloads first-time illness scripts through a background URLSession, so a
//  download keeps going after the player leaves the app. When it finishes with
//  the app in the background, the script is saved to the phone (it then opens
//  offline) and a notification says it's ready; tapping it opens the script.
//
//  Why not the Supabase client: its requests stop a few seconds after the app
//  leaves the screen, and a new script takes about a minute. This sends the
//  same request the client did (POST /functions/v1/illness-script with the
//  player's token), so the server sees no difference.
//

import Foundation
import UIKit
import UserNotifications
import Supabase

struct IllnessScriptDownloadError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class IllnessScriptDownloader: NSObject {
    static let shared = IllnessScriptDownloader()
    static let sessionIdentifier = "AliMirza.Stepordle.illness-scripts"
    /// userInfo key on the "script ready" notification: the condition name.
    static let notificationKey = "illnessScript"

    /// Set by the app delegate when iOS wakes the app for this session.
    var backgroundEventsCompletion: (() -> Void)?

    private var buffers: [Int: Data] = [:]
    private var waiting: [String: [CheckedContinuation<IllnessScript, Error>]] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false          // the player is waiting: don't defer it
        config.sessionSendsLaunchEvents = true  // wake the app when it finishes
        config.timeoutIntervalForRequest = 180  // the server sends a keepalive every 5 s
        // Callbacks on the main queue, so they can touch main-actor state.
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// Recreates the session at launch so downloads that finished while the
    /// app was closed are delivered.
    func reconnect() { _ = session }

    /// Starts (or joins) the download for a condition and waits for it.
    /// Cancelling the caller does not stop the download.
    func fetch(condition: String, reason: String) async throws -> IllnessScript {
        let key = IllnessKey.normalize(condition)
        let alreadyRunning = waiting[key] != nil
        return try await withCheckedThrowingContinuation { continuation in
            waiting[key, default: []].append(continuation)
            guard !alreadyRunning else { return }
            Task { await self.start(condition: condition, key: key, body: ["condition": condition, "reason": reason]) }
        }
    }

    #if DEBUG
    /// `-scriptDownloadTest <condition>`: after a few seconds, sends the
    /// server's read-only status request (no counters bumped, nothing built)
    /// through this same background pipeline. Add `-forceScriptNotify` to
    /// post the "ready" notification even with the app open.
    func debugStatusDownload(condition: String) {
        let key = IllnessKey.normalize(condition)
        Task {
            try? await Task.sleep(for: .seconds(4))
            await start(condition: condition, key: key, body: ["status_for": condition])
        }
    }
    #endif

    private func start(condition: String, key: String, body fields: [String: String]) async {
        do {
            let token = try await AccountManager.shared.supabase.auth.session.accessToken
            var request = URLRequest(url: AccountManager.supabaseURL.appending(path: "functions/v1/illness-script"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(AccountManager.supabaseKey, forHTTPHeaderField: "apikey")

            // Background sessions send a body only from a file.
            let body = try JSONEncoder().encode(fields)
            let file = FileManager.default.temporaryDirectory
                .appending(path: "illness-script-\(UUID().uuidString).json")
            try body.write(to: file)

            let task = session.uploadTask(with: request, fromFile: file)
            task.taskDescription = condition
            task.resume()
        } catch {
            resolve(key: key, with: .failure(IllnessScriptDownloadError(
                message: "Sign-in hasn't finished yet. Try again in a moment.")))
        }
    }

    /// `@MainActor` stated outright (the delegate callbacks enter it via `MainActor.assumeIsolated`):
    /// Xcode 16.4 (CI) has no default main-actor isolation, and this touches the library store.
    @MainActor
    private func finish(task: URLSessionTask, error: Error?) {
        let data = buffers.removeValue(forKey: task.taskIdentifier) ?? Data()
        let condition = task.taskDescription ?? ""
        let key = IllnessKey.normalize(condition)
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0

        guard error == nil, (200..<300).contains(status),
              let script = try? JSONDecoder().decode(IllnessScript.self, from: data) else {
            resolve(key: key, with: .failure(IllnessScriptDownloadError(
                message: error == nil
                    ? "This script didn't come through. Try again."
                    : "Couldn't reach the server. Check your connection and try again.")))
            return
        }

        IllnessLibraryStore.shared.remember(script, requestedAs: condition)
        var notify = UIApplication.shared.applicationState != .active
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-forceScriptNotify") { notify = true }
        #endif
        if notify { notifyReady(script) }
        resolve(key: key, with: .success(script))
    }

    private func resolve(key: String, with result: Result<IllnessScript, Error>) {
        for continuation in waiting.removeValue(forKey: key) ?? [] {
            continuation.resume(with: result)
        }
    }

    private func notifyReady(_ script: IllnessScript) {
        let content = UNMutableNotificationContent()
        content.title = "\(script.condition) is ready"
        content.body = "Saved to your phone, so it opens anytime, even offline."
        content.sound = .default
        content.userInfo = [Self.notificationKey: script.condition]
        let request = UNNotificationRequest(identifier: "rounds.script.\(IllnessKey.normalize(script.condition))",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
        AnalyticsManager.shared.track("illness_script_ready_notified", properties: ["condition": script.condition])
    }
}

extension IllnessScriptDownloader: URLSessionDataDelegate, URLSessionDownloadDelegate {
    /// A background reply often arrives as a file (the system turns the
    /// upload into a download), not as data callbacks. Read it here, before
    /// the system deletes the file.
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let data = (try? Data(contentsOf: location)) ?? Data()
        MainActor.assumeIsolated {
            buffers[downloadTask.taskIdentifier, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            buffers[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { finish(task: task, error: error) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundEventsCompletion?()
            backgroundEventsCompletion = nil
        }
    }
}

// MARK: - App delegate: background wake-ups and notification taps

/// Where a tapped "script ready" notification asks the app to go.
@Observable
final class NotificationRouter {
    static let shared = NotificationRouter()
    var illnessScriptToOpen: String?
}

final class RoundsAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        IllnessScriptDownloader.shared.reconnect()
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-scriptDownloadTest"), i + 1 < args.count {
            IllnessScriptDownloader.shared.debugStatusDownload(condition: args[i + 1])
        }
        #endif
        return true
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == IllnessScriptDownloader.sessionIdentifier else { completionHandler(); return }
        IllnessScriptDownloader.shared.backgroundEventsCompletion = completionHandler
        IllnessScriptDownloader.shared.reconnect()
    }

    // Banners while the app is open stay off, as before this delegate existed.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let condition = response.notification.request.content.userInfo[IllnessScriptDownloader.notificationKey] as? String
        guard let condition else { return }
        await MainActor.run { NotificationRouter.shared.illnessScriptToOpen = condition }
    }
}
