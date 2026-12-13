import AppKit
import Foundation
import UsageCore
import UserNotifications

@MainActor
@Observable
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var sentKeysOrder: [String]
    @ObservationIgnored private var sentKeysSet: Set<String>
    @ObservationIgnored private let sentKeysStorageKey = "notifications.sentKeys"
    @ObservationIgnored private var routingSentAtByKey: [String: TimeInterval]
    @ObservationIgnored private let routingSentAtStorageKey = "notifications.routingSentAt"

    private override init() {
        let saved = defaults.stringArray(forKey: sentKeysStorageKey) ?? []
        var dedupedOrder: [String] = []
        var dedupedSet: Set<String> = []
        dedupedOrder.reserveCapacity(saved.count)
        for key in saved where !dedupedSet.contains(key) {
            dedupedSet.insert(key)
            dedupedOrder.append(key)
        }
        self.sentKeysOrder = dedupedOrder
        self.sentKeysSet = dedupedSet
        if let rawRouting = defaults.dictionary(forKey: routingSentAtStorageKey) as? [String: Double] {
            self.routingSentAtByKey = rawRouting
        } else {
            self.routingSentAtByKey = [:]
        }
        super.init()

        if hasBundleIdentifier {
            UNUserNotificationCenter.current().delegate = self
            refreshAuthorizationStatus()
        }
    }

    private var hasBundleIdentifier: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func refreshAuthorizationStatus() {
        guard hasBundleIdentifier else { return }
        Task { [weak self] in
            let status = await Self.fetchAuthorizationStatus()
            self?.authorizationStatus = status
        }
    }

    nonisolated private static func fetchAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    func requestPermissionIfNeeded() {
        guard hasBundleIdentifier else { return }
        Task { [weak self] in
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            self?.refreshAuthorizationStatus()
        }
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func postUpdateAvailableIfNew(version: String, zh: Bool) {
        guard hasBundleIdentifier else { return }
        let key = "app-update.\(version)"
        guard markIfNew(key) else { return }
        post(
            id: "app-update",
            title: zh ? "发现新版本 v\(version)" : "Version v\(version) is available",
            body: zh
                ? "打开「设置 › 通用」即可查看更新日志并一键更新。"
                : "Open Settings › General to view release notes and install the update."
        )
    }

    func evaluateAlerts(
        official: OfficialQuotaReport,
        local: LocalUsageReport,
        preferences: AppPreferences
    ) {
        guard hasBundleIdentifier else { return }
        let zh = preferences.language.isChinese

        if preferences.enableUsageAlerts && official.hasSnapshot {
            for bucket in official.buckets where !bucket.isResetElapsed && !bucket.isDisabled {
                let resetStamp = bucket.resetTime.map { String(Int($0.timeIntervalSince1970)) } ?? "none"
                let bucketName = QuotaEvaluator.displayName(for: bucket.bucketId, kind: bucket.windowKind, zh: zh)

                if bucket.usedFraction >= 0.95 {
                    let key = "95.\(bucket.bucketId).\(resetStamp)"
                    if markIfNew(key) {
                        post(
                            id: key,
                            title: zh ? "Antigravity 额度即将耗尽" : "Antigravity limit nearly reached",
                            body: zh
                                ? "\(bucketName) 已使用 \(bucket.usedPercentageInt)%，请注意控制节奏。"
                                : "\(bucketName) reached \(bucket.usedPercentageInt)%."
                        )
                    }
                } else if bucket.isOverPace, let safe = bucket.safeLineFraction {
                    let key = "pace.\(bucket.bucketId).\(resetStamp)"
                    if markIfNew(key) {
                        post(
                            id: key,
                            title: zh ? "Antigravity 消耗超过安全线" : "Antigravity usage past safe line",
                            body: zh
                                ? "\(bucketName) 已用 \(bucket.usedPercentageInt)%（当前安全线 \(UsageFormatter.percentage(safe))）。"
                                : "\(bucketName) is at \(bucket.usedPercentageInt)% (safe line \(UsageFormatter.percentage(safe)))."
                        )
                    }
                }
            }
        }

        if preferences.enableBillingReminders,
           preferences.billingDay > 0,
           let period = local.monthPeriod {
            let days = period.remainingDays
            if days == 3 || days == 1 {
                let dayStamp = CachedFormatters.enDay.string(from: Date())
                let key = "billing.\(days)d.\(dayStamp)"
                if markIfNew(key) {
                    post(
                        id: key,
                        title: zh ? "Antigravity 订阅即将续费" : "Antigravity subscription renewal soon",
                        body: zh
                            ? "距离本账单周期结束还剩 \(days) 天（每月 \(preferences.billingDay) 日）。"
                            : "\(days) day(s) left in your current billing cycle (day \(preferences.billingDay))."
                    )
                }
            }
        }

        let routingEval = RoutingAlertEvaluator.evaluate(
            candidates: local.hardRoutingAlertCandidates,
            sentAtByKey: routingSentAtByKey,
            enabled: preferences.enableRoutingAlerts,
            enabledWatermarkEpoch: preferences.routingAlertsEnabledAt,
            now: Date()
        )
        if routingEval.updatedSentAtByKey != routingSentAtByKey {
            routingSentAtByKey = routingEval.updatedSentAtByKey
            defaults.set(routingSentAtByKey, forKey: routingSentAtStorageKey)
        }
        for item in routingEval.toSend {
            post(
                id: item.dedupKey,
                title: zh ? item.notificationTitleZh : item.notificationTitleEn,
                body: zh ? item.notificationBodyZh : item.notificationBodyEn
            )
        }
    }

    private func markIfNew(_ key: String) -> Bool {
        guard !sentKeysSet.contains(key) else { return false }
        sentKeysOrder.append(key)
        sentKeysSet.insert(key)
        // Keep bounded FIFO history so oldest notification keys age out deterministically.
        if sentKeysOrder.count > 120 {
            let overflow = sentKeysOrder.count - 80
            let removed = sentKeysOrder.prefix(overflow)
            sentKeysOrder.removeFirst(overflow)
            for item in removed {
                sentKeysSet.remove(item)
            }
        }
        defaults.set(sentKeysOrder, forKey: sentKeysStorageKey)
        return true
    }

    private func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
