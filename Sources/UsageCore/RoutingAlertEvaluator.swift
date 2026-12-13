import Foundation

public struct RoutingNotificationItem: Sendable, Equatable {
    public let dedupKey: String
    public let conversationId: String
    public let title: String
    public let event: RoutingEvent
    public let notificationTitleZh: String
    public let notificationBodyZh: String
    public let notificationTitleEn: String
    public let notificationBodyEn: String

    public init(
        dedupKey: String,
        conversationId: String,
        title: String,
        event: RoutingEvent,
        notificationTitleZh: String,
        notificationBodyZh: String,
        notificationTitleEn: String,
        notificationBodyEn: String
    ) {
        self.dedupKey = dedupKey
        self.conversationId = conversationId
        self.title = title
        self.event = event
        self.notificationTitleZh = notificationTitleZh
        self.notificationBodyZh = notificationBodyZh
        self.notificationTitleEn = notificationTitleEn
        self.notificationBodyEn = notificationBodyEn
    }
}

/// Pure, deterministic evaluator for macOS routing anomaly notifications.
/// Uses a dedicated 48h TTL-pruned map (never count-limited FIFO) keyed by stable turn identity
/// so transcript rewrites, restarts, or >120 burst events cannot cause duplicate alert storms.
public enum RoutingAlertEvaluator {
    public static let recencyWindowMs: Int64 = 15 * 60 * 1000
    public static let dedupTTLSeconds: TimeInterval = 48 * 3600

    public static func dedupKey(conversationId: String, event: RoutingEvent) -> String {
        "v\(RoutingAnomalyDetector.routingRuleVersion)|\(conversationId)|\(event.kind.rawValue)|\(event.anchorTimestampMs)|\(event.modelKey)"
    }

    public static func evaluate(
        candidates: [RoutingAnomalyDetector.RoutingAlertCandidate],
        sentAtByKey: [String: TimeInterval],
        enabled: Bool,
        enabledWatermarkEpoch: TimeInterval,
        now: Date
    ) -> (toSend: [RoutingNotificationItem], updatedSentAtByKey: [String: TimeInterval]) {
        let nowEpoch = now.timeIntervalSince1970
        let nowMs = Int64((nowEpoch * 1000.0).rounded())
        let watermarkMs = Int64((enabledWatermarkEpoch * 1000.0).rounded())

        // 1. Prune only by TTL (48h), never by count cap.
        var updated: [String: TimeInterval] = [:]
        updated.reserveCapacity(sentAtByKey.count)
        for (key, sentAt) in sentAtByKey {
            guard sentAt.isFinite else { continue }
            let age = nowEpoch - sentAt
            if age <= dedupTTLSeconds && age >= -86_400 {
                updated[key] = sentAt
            }
        }

        guard enabled else {
            return ([], updated)
        }

        var toSend: [RoutingNotificationItem] = []
        for candidate in candidates {
            let ev = candidate.event
            // Only confirmed hard anomalies may ever send a system notification.
            guard ev.severity == .hard else { continue }
            // Suppress historical anomalies that occurred before alerts were enabled.
            guard ev.anchorTimestampMs >= watermarkMs else { continue }
            // Suppress stale anomalies outside the 15-minute active recency window.
            let ageMs = nowMs - ev.anchorTimestampMs
            guard ageMs <= recencyWindowMs && ageMs >= -60_000 else { continue }

            let key = dedupKey(conversationId: candidate.conversationId, event: ev)
            if updated[key] != nil {
                continue
            }

            updated[key] = nowEpoch
            let rawTitle = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortTitle: String
            if rawTitle.isEmpty {
                shortTitle = String(candidate.conversationId.prefix(8))
            } else if rawTitle.count > 32 {
                shortTitle = String(rawTitle.prefix(31)) + "…"
            } else {
                shortTitle = rawTitle
            }

            toSend.append(RoutingNotificationItem(
                dedupKey: key,
                conversationId: candidate.conversationId,
                title: shortTitle,
                event: ev,
                notificationTitleZh: "Antigravity 路由异常",
                notificationBodyZh: "「\(shortTitle)」\(ev.summaryZh)",
                notificationTitleEn: "Antigravity routing anomaly",
                notificationBodyEn: "\"\(shortTitle)\": \(ev.summaryEn)"
            ))
        }

        return (toSend, updated)
    }
}
