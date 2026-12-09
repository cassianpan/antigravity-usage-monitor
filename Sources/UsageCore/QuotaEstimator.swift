import Foundation
import Synchronization

public struct QuotaCapacityEstimate: Sendable, Equatable {
    public let fullCostUSD: Double
    public let fullTokens: Int
    public let isBlendedWithPrior: Bool
    public let usedPriorOnly: Bool
    public let sampleCount: Int

    public init(
        fullCostUSD: Double,
        fullTokens: Int,
        isBlendedWithPrior: Bool = false,
        usedPriorOnly: Bool = false,
        sampleCount: Int = 0
    ) {
        self.fullCostUSD = fullCostUSD
        self.fullTokens = fullTokens
        self.isBlendedWithPrior = isBlendedWithPrior
        self.usedPriorOnly = usedPriorOnly
        self.sampleCount = sampleCount
    }
}

/// Hybrid full-capacity quota estimator combining:
/// 1. Monotonic active-cycle sampling + mid-cycle reset detection
/// 2. Theil-Sen median slope (Δcost / Δu) resistant to cross-device/web usage offsets
/// 3. Cross-cycle Empirical Bayes shrinkage (`w = u / (u + u0)`) with multi-point regime-shift bypass
public final class QuotaEstimator: Sendable {
    public struct Sample: Codable, Sendable, Equatable {
        public let u: Double
        public let costUSD: Double
        public let tokens: Int
        public let requests: Int

        public init(u: Double, costUSD: Double, tokens: Int, requests: Int) {
            self.u = u
            self.costUSD = costUSD
            self.tokens = tokens
            self.requests = requests
        }
    }

    private struct WindowState: Codable, Sendable, Equatable {
        var resetEpoch: Double
        var samples: [Sample]
        var priorCostUSD: Double?
        var priorTokens: Int?
        var lastUsed: Double
        var lastRequests: Int
        var lastCostUSD: Double
        var lastTokens: Int
        /// Persisted across refreshes/restarts after a mid-cycle quota bounce so raw `cost / u`
        /// ratios remain suppressed until a fresh multi-point Theil-Sen slope forms.
        var awaitingPostBounceSlope: Bool
        /// True whenever the active cycle experienced a mid-cycle bounce or abnormal reset,
        /// so cumulative `k_c` uses the post-bounce segment slope instead of full-cycle `cost / u`.
        var cycleBounced: Bool
        /// First observed soft drop (0.5%–2%) or zero reading awaiting a second consecutive confirmation.
        var pendingBounceU: Double?
        /// Capture timestamp (Unix epoch seconds) of the first pending bounce observation,
        /// ensuring duplicate timer ticks on the same snapshot never confirm a bounce.
        var pendingBounceCapturedEpoch: Double?
        /// Monotonic capture timestamp (Unix epoch seconds) of the latest accepted observation.
        var lastCapturedEpoch: Double?
        /// Normalized plan tier string (`[a-z0-9 _-]`, <= 32 chars) used to detect plan changes.
        var planTier: String?
        /// Persisted after a plan tier switch so stale fallback priors cannot resurrect the old tier's prior.
        var tierResetPriorSuppressed: Bool

        enum CodingKeys: String, CodingKey {
            case resetEpoch
            case samples
            case priorCostUSD
            case priorTokens
            case lastUsed
            case lastRequests
            case lastCostUSD
            case lastTokens
            case awaitingPostBounceSlope
            case cycleBounced
            case pendingBounceU
            case pendingBounceCapturedEpoch
            case lastCapturedEpoch
            case planTier
            case tierResetPriorSuppressed
        }

        init(
            resetEpoch: Double,
            samples: [Sample],
            priorCostUSD: Double?,
            priorTokens: Int?,
            lastUsed: Double,
            lastRequests: Int,
            lastCostUSD: Double,
            lastTokens: Int,
            awaitingPostBounceSlope: Bool = false,
            cycleBounced: Bool = false,
            pendingBounceU: Double? = nil,
            pendingBounceCapturedEpoch: Double? = nil,
            lastCapturedEpoch: Double? = nil,
            planTier: String? = nil,
            tierResetPriorSuppressed: Bool = false
        ) {
            self.resetEpoch = resetEpoch
            self.samples = samples
            self.priorCostUSD = priorCostUSD
            self.priorTokens = priorTokens
            self.lastUsed = lastUsed
            self.lastRequests = lastRequests
            self.lastCostUSD = lastCostUSD
            self.lastTokens = lastTokens
            self.awaitingPostBounceSlope = awaitingPostBounceSlope
            self.cycleBounced = cycleBounced
            self.pendingBounceU = pendingBounceU
            self.pendingBounceCapturedEpoch = pendingBounceCapturedEpoch
            self.lastCapturedEpoch = lastCapturedEpoch
            self.planTier = planTier
            self.tierResetPriorSuppressed = tierResetPriorSuppressed
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.resetEpoch = try c.decode(Double.self, forKey: .resetEpoch)
            self.samples = try c.decode([Sample].self, forKey: .samples)
            self.priorCostUSD = try c.decodeIfPresent(Double.self, forKey: .priorCostUSD)
            self.priorTokens = try c.decodeIfPresent(Int.self, forKey: .priorTokens)
            self.lastUsed = try c.decode(Double.self, forKey: .lastUsed)
            self.lastRequests = try c.decode(Int.self, forKey: .lastRequests)
            self.lastCostUSD = try c.decode(Double.self, forKey: .lastCostUSD)
            self.lastTokens = try c.decode(Int.self, forKey: .lastTokens)
            self.awaitingPostBounceSlope = try c.decodeIfPresent(Bool.self, forKey: .awaitingPostBounceSlope) ?? false
            self.cycleBounced = try c.decodeIfPresent(Bool.self, forKey: .cycleBounced) ?? false
            self.pendingBounceU = try c.decodeIfPresent(Double.self, forKey: .pendingBounceU)
            self.pendingBounceCapturedEpoch = try c.decodeIfPresent(Double.self, forKey: .pendingBounceCapturedEpoch)
            self.lastCapturedEpoch = try c.decodeIfPresent(Double.self, forKey: .lastCapturedEpoch)
            self.planTier = QuotaEstimator.normalizePlanTier(try c.decodeIfPresent(String.self, forKey: .planTier))
            self.tierResetPriorSuppressed = try c.decodeIfPresent(Bool.self, forKey: .tierResetPriorSuppressed) ?? false
        }
    }

    private struct ActiveEstimate {
        let slopeCost: Double?
        let span: Double
        let isOffset: Bool
        let kCumCost: Double?
        let activeCostEst: Double?
        let activeTokEst: Double?
    }

    private struct StorageFile: VersionedJSONPayload {
        var version: Int
        var windows: [String: WindowState]
    }

    private struct State: Sendable {
        var windows: [String: WindowState] = [:]
        var loaded = false
        var readOnlyFutureVersion = false
        var mutationGeneration: UInt64 = 0
    }

    private static let maxSamples = 40
    private static let sampleMinStep = 0.002
    private static let bounceSoftDelta = 0.005
    private static let bounceHardDelta = 0.02
    private static let zeroBounceMinLastUsed = 0.02
    private static let resetShiftSeconds: TimeInterval = 120
    private static let normalRolloverMinGapSeconds: TimeInterval = 6 * 86_400
    private static let shiftHighRatio = 1.45
    private static let shiftLowRatio = 0.68

    // Weekly window calibration constants
    private static let coldMinUsed = 0.02
    private static let coldMinReqs = 5
    private static let soloMinUsed = 0.05
    private static let warmMinUsed = 0.01
    private static let priorShrinkU0 = 0.025
    private static let slopeMinSpan = 0.02
    private static let slopeMinPairDu = 0.004
    private static let shiftMinSpan = 0.03
    private static let slopeTrustSpan = 0.05
    private static let offsetInterceptFrac = 0.20
    private static let shiftMinUsed = 0.03
    private static let shiftMinReqs = 8
    private static let priorUpdateMinUsed = 0.08
    private static let priorUpdateMinReqs = 10

    public static var defaultCalibrationURL: URL {
        UsageLedger.defaultStorageDirectory
            .appendingPathComponent("usage-monitor-quota-calibration-v1.json", isDirectory: false)
    }

    private let fileURL: URL?
    private let state = Mutex<State>(State())
    private let ioState = Mutex<UInt64>(0)

    public init(fileURL: URL? = QuotaEstimator.defaultCalibrationURL) {
        self.fileURL = fileURL
    }

    private static func orderedValidPoints(
        samples: [Sample],
        livePoint: Sample?,
        value: (Sample) -> Double
    ) -> [Sample] {
        var pts = samples
            .filter { $0.u.isFinite && $0.u > 0 && value($0).isFinite && value($0) > 0 }
            .sorted { $0.u < $1.u }
        if let live = livePoint, live.u.isFinite, live.u > 0, value(live).isFinite, value(live) > 0 {
            if let last = pts.last {
                if live.u > last.u + 1e-6 {
                    pts.append(live)
                }
            } else {
                pts.append(live)
            }
        }
        return pts
    }

    /// Computes Theil-Sen median slope `median(Δv / Δu)` over all pairs with `du > 0 && du >= minPairDu`.
    public static func computeTheilSenSlope(
        samples: [Sample],
        livePoint: Sample?,
        minSpan: Double = 0.02,
        minPairDu: Double = 0.004,
        value: (Sample) -> Double
    ) -> Double? {
        let pts = orderedValidPoints(samples: samples, livePoint: livePoint, value: value)
        guard pts.count >= 3 else { return nil }
        let spanU = pts[pts.count - 1].u - pts[0].u
        guard spanU.isFinite && spanU >= minSpan else { return nil }

        let effectiveMinDu = max(1e-9, minPairDu.isFinite ? minPairDu : 0.004)
        var slopes: [Double] = []
        for i in 0..<pts.count {
            for j in (i + 1)..<pts.count {
                let du = pts[j].u - pts[i].u
                let dv = value(pts[j]) - value(pts[i])
                if du > 0 && du >= effectiveMinDu && dv > 0 {
                    let slope = dv / du
                    if slope.isFinite {
                        slopes.append(slope)
                    }
                }
            }
        }
        guard slopes.count >= 2 else { return nil }
        return median(slopes)
    }

    /// Computes span-weighted `k_act` estimate fusing Theil-Sen slope and cumulative (or post-bounce segment) rate,
    /// with intercept-based cross-device offset detection. Shared by live estimation and cycle rollover archiving.
    private static func computeActiveEstimate(
        samples: [Sample],
        live: Sample,
        includeLiveInSlope: Bool,
        cycleBounced: Bool,
        awaitingPostBounceSlope: Bool
    ) -> ActiveEstimate {
        let slopeLivePoint: Sample? = includeLiveInSlope ? live : nil
        let costPts = orderedValidPoints(samples: samples, livePoint: slopeLivePoint, value: \.costUSD)
        let span = (costPts.count >= 2) ? (costPts[costPts.count - 1].u - costPts[0].u) : 0.0
        let slopeCost = computeTheilSenSlope(
            samples: samples,
            livePoint: slopeLivePoint,
            minSpan: slopeMinSpan,
            minPairDu: slopeMinPairDu,
            value: \.costUSD
        )
        let slopeTok = computeTheilSenSlope(
            samples: samples,
            livePoint: slopeLivePoint,
            minSpan: slopeMinSpan,
            minPairDu: slopeMinPairDu,
            value: { Double($0.tokens) }
        )
        let tokPts = orderedValidPoints(samples: samples, livePoint: slopeLivePoint, value: { Double($0.tokens) })

        if let sc = slopeCost, sc.isFinite, sc > 0 {
            let intercepts = costPts.map { $0.costUSD - sc * $0.u }
            let b = median(intercepts)
            let isOffset = abs(b) / max(live.costUSD, 1e-9) > offsetInterceptFrac

            let kCumCost: Double
            if cycleBounced, let firstPt = costPts.first {
                let du = live.u - firstPt.u
                let dc = live.costUSD - firstPt.costUSD
                if du > 1e-9 && dc > 0 && (dc / du).isFinite {
                    kCumCost = dc / du
                } else {
                    kCumCost = sc
                }
            } else {
                let raw = live.costUSD / live.u
                kCumCost = (raw.isFinite && raw > 0) ? raw : sc
            }

            let a = span / (span + slopeTrustSpan)
            let blendedActiveCost = isOffset ? sc : (a * sc + (1.0 - a) * kCumCost)
            let activeCostEst = (blendedActiveCost.isFinite && blendedActiveCost > 0) ? blendedActiveCost : sc

            let activeTokEst: Double?
            if let st = slopeTok, st.isFinite, st > 0 {
                let kCumTok: Double
                if cycleBounced, let firstTokPt = tokPts.first {
                    let du = live.u - firstTokPt.u
                    let dt = Double(live.tokens - firstTokPt.tokens)
                    if du > 1e-9 && dt > 0 && (dt / du).isFinite {
                        kCumTok = dt / du
                    } else {
                        kCumTok = st
                    }
                } else {
                    let raw = Double(live.tokens) / live.u
                    kCumTok = (raw.isFinite && raw > 0) ? raw : st
                }
                let blendedTok = isOffset ? st : (a * st + (1.0 - a) * kCumTok)
                activeTokEst = (blendedTok.isFinite && blendedTok > 0) ? blendedTok : st
            } else {
                let rawTok = Double(live.tokens) / live.u
                activeTokEst = (rawTok.isFinite && rawTok > 0) ? rawTok : nil
            }

            return ActiveEstimate(
                slopeCost: sc,
                span: span,
                isOffset: isOffset,
                kCumCost: kCumCost,
                activeCostEst: activeCostEst,
                activeTokEst: activeTokEst
            )
        }

        let rawRatioCost = live.costUSD / live.u
        let ratioCost = (rawRatioCost.isFinite && rawRatioCost > 0) ? rawRatioCost : nil
        let activeCostEst = awaitingPostBounceSlope ? nil : ratioCost

        let activeTokEst: Double?
        if let st = slopeTok, st.isFinite, st > 0 {
            let tokSpan = (tokPts.count >= 2) ? (tokPts[tokPts.count - 1].u - tokPts[0].u) : 0.0
            let aTok = tokSpan / (tokSpan + slopeTrustSpan)
            let kCumTok: Double
            if cycleBounced, let firstTokPt = tokPts.first {
                let du = live.u - firstTokPt.u
                let dt = Double(live.tokens - firstTokPt.tokens)
                kCumTok = (du > 1e-9 && dt > 0 && (dt / du).isFinite) ? (dt / du) : st
            } else {
                let raw = Double(live.tokens) / live.u
                kCumTok = (raw.isFinite && raw > 0) ? raw : st
            }
            let blendedTok = aTok * st + (1.0 - aTok) * kCumTok
            activeTokEst = (blendedTok.isFinite && blendedTok > 0) ? blendedTok : st
        } else {
            let rawTokRatio = Double(live.tokens) / live.u
            let tokRatio = (rawTokRatio.isFinite && rawTokRatio > 0) ? rawTokRatio : nil
            activeTokEst = awaitingPostBounceSlope ? nil : tokRatio
        }

        return ActiveEstimate(
            slopeCost: nil,
            span: span,
            isOffset: false,
            kCumCost: ratioCost,
            activeCostEst: activeCostEst,
            activeTokEst: activeTokEst
        )
    }

    private static func normalizePlanTier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lowered = raw.lowercased()
        var sanitized = ""
        sanitized.reserveCapacity(min(32, lowered.count))
        var pendingSpace = false
        for scalar in lowered.unicodeScalars {
            let v = scalar.value
            let isAllowed = (v >= 0x61 && v <= 0x7A) // a-z
                || (v >= 0x30 && v <= 0x39) // 0-9
                || v == 0x5F // _
                || v == 0x2D // -
            if isAllowed {
                if pendingSpace && !sanitized.isEmpty {
                    if sanitized.count >= 32 { break }
                    sanitized.append(" ")
                }
                pendingSpace = false
                if sanitized.count >= 32 { break }
                sanitized.append(Character(scalar))
            } else if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                if !sanitized.isEmpty {
                    pendingSpace = true
                }
            }
        }
        while sanitized.last == " " {
            sanitized.removeLast()
        }
        return sanitized.isEmpty ? nil : sanitized
    }

    /// Records the latest weekly observation (when `recordObservation == true` and non-stale)
    /// and returns the calibrated full-week capacity estimate.
    public func observeAndEstimateWeekly(
        accountKey: String,
        resetTime: Date?,
        usedFraction: Double,
        spentCostUSD: Double,
        spentTokens: Int,
        requestCount: Int,
        recordObservation: Bool = true,
        fallbackPriorCostUSD: Double? = nil,
        fallbackPriorTokens: Int? = nil,
        capturedAt: Date? = nil,
        planTier: String? = nil
    ) -> QuotaCapacityEstimate? {
        let canPersist = ensureLoaded()

        let normalizedAccount = accountKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = "\(normalizedAccount.isEmpty ? "default" : normalizedAccount)|weekly"
        let rawResetEpoch = resetTime?.timeIntervalSince1970 ?? 0
        let resetEpoch = rawResetEpoch.isFinite ? rawResetEpoch : 0
        let capturedEpoch: Double? = capturedAt.flatMap { date in
            let epoch = date.timeIntervalSince1970
            return (epoch.isFinite && epoch > 0) ? epoch : nil
        }
        let normalizedTier = Self.normalizePlanTier(planTier)

        let (estimate, pendingSave): (QuotaCapacityEstimate?, (StorageFile, UInt64)?) = state.withLock { store in
            var dirty = false
            let validFallbackCost: Double? = {
                guard let fb = fallbackPriorCostUSD, fb.isFinite, fb > 0 else { return nil }
                return fb
            }()
            let validFallbackTokens: Int? = {
                guard let fbt = fallbackPriorTokens, fbt > 0 else { return nil }
                return fbt
            }()

            var window = store.windows[key] ?? WindowState(
                resetEpoch: resetEpoch,
                samples: [],
                priorCostUSD: validFallbackCost,
                priorTokens: validFallbackTokens,
                lastUsed: 0,
                lastRequests: 0,
                lastCostUSD: 0,
                lastTokens: 0,
                awaitingPostBounceSlope: false,
                cycleBounced: false,
                pendingBounceU: nil,
                pendingBounceCapturedEpoch: nil,
                lastCapturedEpoch: nil,
                planTier: nil,
                tierResetPriorSuppressed: false
            )

            func priorOnlyResult(_ flush: (StorageFile, UInt64)? = nil) -> (QuotaCapacityEstimate?, (StorageFile, UInt64)?) {
                if let priorCost = window.priorCostUSD, priorCost.isFinite, priorCost > 0 {
                    return (
                        QuotaCapacityEstimate(
                            fullCostUSD: priorCost,
                            fullTokens: window.priorTokens ?? 0,
                            isBlendedWithPrior: false,
                            usedPriorOnly: true,
                            sampleCount: window.samples.count
                        ),
                        flush
                    )
                }
                return (nil, flush)
            }

            // 1. Out-of-order snapshot protection (checked before any state mutation).
            if let cap = capturedEpoch {
                if let lastCap = window.lastCapturedEpoch, lastCap.isFinite, cap < lastCap - 1.0 {
                    return priorOnlyResult()
                }
                // An older resetEpoch that is not a valid future early-reset observation is out-of-order.
                if resetEpoch > 0 && window.resetEpoch > 0 && resetEpoch < window.resetEpoch - Self.resetShiftSeconds {
                    let isValidFutureEarlyReset = recordObservation && resetEpoch > cap
                    if !isValidFutureEarlyReset {
                        return priorOnlyResult()
                    }
                }
            } else {
                // Legacy contract when `capturedAt` is omitted: strict monotonic forward cycle progression.
                if resetEpoch > 0 && window.resetEpoch > 0 && resetEpoch < window.resetEpoch - Self.resetShiftSeconds {
                    return priorOnlyResult()
                }
            }

            // 2. Plan tier change detection (e.g. Pro -> Ultra): clear stale prior and active cycle state,
            // and suppress legacy fallback prior seeding until a new cycle prior is established.
            var planTierChanged = false
            if recordObservation, let newTier = normalizedTier {
                if let oldTier = Self.normalizePlanTier(window.planTier) {
                    if oldTier != newTier {
                        window.priorCostUSD = nil
                        window.priorTokens = nil
                        window.samples = []
                        window.lastUsed = 0
                        window.lastRequests = 0
                        window.lastCostUSD = 0
                        window.lastTokens = 0
                        window.awaitingPostBounceSlope = false
                        window.cycleBounced = false
                        window.pendingBounceU = nil
                        window.pendingBounceCapturedEpoch = nil
                        window.planTier = newTier
                        window.tierResetPriorSuppressed = true
                        if resetEpoch > 0 {
                            window.resetEpoch = resetEpoch
                        }
                        if let cap = capturedEpoch {
                            window.lastCapturedEpoch = cap
                        }
                        planTierChanged = true
                        dirty = true
                    } else if window.planTier != newTier {
                        window.planTier = newTier
                        dirty = true
                    }
                } else {
                    window.planTier = newTier
                    dirty = true
                }
            }

            // Seed prior from legacy fallback for existing windows unless suppressed by a plan tier switch.
            if window.priorCostUSD == nil && !window.tierResetPriorSuppressed, let fb = validFallbackCost {
                window.priorCostUSD = fb
                if let fbt = validFallbackTokens { window.priorTokens = fbt }
                dirty = true
            }

            // 3. Abnormal reset (early reset / non-full-week anchor drift) vs normal cycle rollover.
            if !planTierChanged && recordObservation {
                let isEarlyReset: Bool = {
                    guard let cap = capturedEpoch,
                          cap >= (window.lastCapturedEpoch ?? 0) - 1.0,
                          resetEpoch > 0,
                          window.resetEpoch > 0 else { return false }
                    return resetEpoch < window.resetEpoch - Self.resetShiftSeconds && resetEpoch > cap
                }()

                let isNonFullWeekAnchorDrift: Bool = {
                    guard let cap = capturedEpoch,
                          cap >= (window.lastCapturedEpoch ?? 0) - 1.0,
                          resetEpoch > 0,
                          window.resetEpoch > 0 else { return false }
                    let gap = resetEpoch - window.resetEpoch
                    return gap > Self.resetShiftSeconds
                        && gap < Self.normalRolloverMinGapSeconds
                        && cap < window.resetEpoch - Self.resetShiftSeconds
                }()

                if isEarlyReset || isNonFullWeekAnchorDrift {
                    // Preserve historical prior untouched; restart active sampling cleanly.
                    window.resetEpoch = resetEpoch
                    if let cap = capturedEpoch {
                        window.lastCapturedEpoch = cap
                    }
                    window.samples = []
                    window.cycleBounced = true
                    window.awaitingPostBounceSlope = true
                    window.pendingBounceU = nil
                    window.pendingBounceCapturedEpoch = nil
                    window.lastUsed = 0
                    window.lastRequests = 0
                    window.lastCostUSD = 0
                    window.lastTokens = 0
                    dirty = true
                } else if resetEpoch > 0 && window.resetEpoch > 0 && resetEpoch > window.resetEpoch + Self.resetShiftSeconds {
                    // Normal forward cycle rollover -> archive previous cycle using k_act fusion.
                    if window.lastUsed >= Self.priorUpdateMinUsed
                        && window.lastRequests >= Self.priorUpdateMinReqs
                        && window.lastCostUSD.isFinite
                        && window.lastCostUSD > 0 {
                        let archiveAnchor = Sample(
                            u: window.lastUsed,
                            costUSD: window.lastCostUSD,
                            tokens: max(0, window.lastTokens),
                            requests: max(0, window.lastRequests)
                        )
                        let archiveEst = Self.computeActiveEstimate(
                            samples: window.samples,
                            live: archiveAnchor,
                            includeLiveInSlope: true,
                            cycleBounced: window.cycleBounced,
                            awaitingPostBounceSlope: window.awaitingPostBounceSlope
                        )
                        if let prevCostEst = archiveEst.activeCostEst, prevCostEst.isFinite, prevCostEst > 0 {
                            if let oldPrior = window.priorCostUSD, oldPrior.isFinite, oldPrior > 0 {
                                window.priorCostUSD = 0.5 * oldPrior + 0.5 * prevCostEst
                            } else {
                                window.priorCostUSD = prevCostEst
                            }
                            window.tierResetPriorSuppressed = false
                            if let prevTokEst = archiveEst.activeTokEst, prevTokEst.isFinite, prevTokEst > 0 {
                                if let oldTok = window.priorTokens, oldTok > 0 {
                                    window.priorTokens = Self.safeRoundedInt(0.5 * Double(oldTok) + 0.5 * prevTokEst, fallback: oldTok)
                                } else {
                                    window.priorTokens = Self.safeRoundedInt(prevTokEst, fallback: 0)
                                }
                            }
                        }
                    }
                    window.resetEpoch = resetEpoch
                    window.samples = []
                    window.lastUsed = 0
                    window.lastRequests = 0
                    window.lastCostUSD = 0
                    window.lastTokens = 0
                    window.awaitingPostBounceSlope = false
                    window.cycleBounced = false
                    window.pendingBounceU = nil
                    window.pendingBounceCapturedEpoch = nil
                    dirty = true
                } else if resetEpoch > 0 && window.resetEpoch == 0 {
                    window.resetEpoch = resetEpoch
                    dirty = true
                }
            }

            func isDistinctPendingCapture() -> Bool {
                if let pendingCap = window.pendingBounceCapturedEpoch {
                    guard let cap = capturedEpoch else { return false }
                    return cap > pendingCap + 1.0
                }
                return true
            }

            // 4. Debounced mid-cycle zeroing (`u == 0` after significant usage) and tiered bounce debouncing.
            let liveSample: Sample?
            if recordObservation && usedFraction.isFinite && usedFraction == 0 && window.lastUsed >= Self.zeroBounceMinLastUsed {
                if window.pendingBounceU == 0.0 {
                    if isDistinctPendingCapture() {
                        // Second consecutive zero reading with a distinct capture timestamp confirms mid-cycle zeroing.
                        window.samples = []
                        window.awaitingPostBounceSlope = true
                        window.cycleBounced = true
                        window.pendingBounceU = nil
                        window.pendingBounceCapturedEpoch = nil
                        window.lastUsed = 0
                        window.lastRequests = 0
                        window.lastCostUSD = 0
                        window.lastTokens = 0
                        dirty = true
                    }
                } else {
                    // Single zero reading (e.g. snapshot missing `remainingFraction`): mark pending without clearing samples.
                    window.pendingBounceU = 0.0
                    window.pendingBounceCapturedEpoch = capturedEpoch
                    dirty = true
                }
                if let cap = capturedEpoch, window.lastCapturedEpoch == nil || cap > window.lastCapturedEpoch! {
                    window.lastCapturedEpoch = cap
                    dirty = true
                }
                liveSample = nil
            } else if usedFraction.isFinite && usedFraction > 0 && usedFraction <= 1.0 && spentCostUSD.isFinite && spentCostUSD > 0 {
                let sample = Sample(u: usedFraction, costUSD: spentCostUSD, tokens: max(0, spentTokens), requests: max(0, requestCount))
                liveSample = sample

                if recordObservation {
                    var isSoftPendingBounce = false
                    if let last = window.samples.last, sample.u < last.u - Self.bounceSoftDelta {
                        if last.u - sample.u > Self.bounceHardDelta {
                            // Hard drop (>2%): immediate mid-cycle bounce reset.
                            window.samples = [sample]
                            window.awaitingPostBounceSlope = true
                            window.cycleBounced = true
                            window.pendingBounceU = nil
                            window.pendingBounceCapturedEpoch = nil
                            dirty = true
                        } else if let pendingU = window.pendingBounceU, pendingU > 0 {
                            if !isDistinctPendingCapture() {
                                // Re-evaluating the same snapshot on a timer tick does not count as a second observation.
                                isSoftPendingBounce = true
                            } else {
                                // Second consecutive soft drop with a distinct snapshot confirms mid-cycle bounce.
                                window.samples = [sample]
                                window.awaitingPostBounceSlope = true
                                window.cycleBounced = true
                                window.pendingBounceU = nil
                                window.pendingBounceCapturedEpoch = nil
                                dirty = true
                            }
                        } else {
                            // First soft drop (0.5%–2%): require a second consecutive observation before clearing samples.
                            window.pendingBounceU = sample.u
                            window.pendingBounceCapturedEpoch = capturedEpoch
                            isSoftPendingBounce = true
                            dirty = true
                        }
                    } else {
                        if window.pendingBounceU != nil || window.pendingBounceCapturedEpoch != nil {
                            window.pendingBounceU = nil
                            window.pendingBounceCapturedEpoch = nil
                            dirty = true
                        }
                        if window.samples.isEmpty
                            || (sample.u >= (window.samples.last?.u ?? 0) + Self.sampleMinStep
                                && sample.costUSD >= (window.samples.last?.costUSD ?? 0)) {
                            window.samples.append(sample)
                            if window.samples.count > Self.maxSamples {
                                window.samples = Self.thinSamples(window.samples, limit: Self.maxSamples)
                            }
                            dirty = true
                        }
                    }

                    if !isSoftPendingBounce,
                       sample.u != window.lastUsed || sample.requests != window.lastRequests || abs(sample.costUSD - window.lastCostUSD) > 0.01 {
                        window.lastUsed = sample.u
                        window.lastRequests = sample.requests
                        window.lastCostUSD = sample.costUSD
                        window.lastTokens = sample.tokens
                        dirty = true
                    }

                    if let cap = capturedEpoch, window.lastCapturedEpoch == nil || cap > window.lastCapturedEpoch! {
                        window.lastCapturedEpoch = cap
                        dirty = true
                    }
                }
            } else {
                liveSample = nil
                if recordObservation && usedFraction.isFinite && usedFraction >= 0 && usedFraction <= 1.0 {
                    if let cap = capturedEpoch, window.lastCapturedEpoch == nil || cap > window.lastCapturedEpoch! {
                        window.lastCapturedEpoch = cap
                        dirty = true
                    }
                }
            }

            // 5. Compute span-weighted `k_act` active-cycle estimate.
            var activeEst: ActiveEstimate? = nil
            if let live = liveSample {
                let computed = Self.computeActiveEstimate(
                    samples: window.samples,
                    live: live,
                    includeLiveInSlope: recordObservation,
                    cycleBounced: window.cycleBounced,
                    awaitingPostBounceSlope: window.awaitingPostBounceSlope
                )
                if computed.slopeCost != nil && window.awaitingPostBounceSlope {
                    window.awaitingPostBounceSlope = false
                    dirty = true
                }
                activeEst = computed
            }

            store.windows[key] = window

            let flushPayload: (StorageFile, UInt64)?
            if dirty {
                store.mutationGeneration &+= 1
                if canPersist && !store.readOnlyFutureVersion {
                    flushPayload = (StorageFile(version: 1, windows: store.windows), store.mutationGeneration)
                } else {
                    flushPayload = nil
                }
            } else {
                flushPayload = nil
            }

            let effectivePriorCost = window.priorCostUSD
            let effectivePriorTokens = window.priorTokens
            let sampleCount = window.samples.count
            let slopeCost = activeEst?.slopeCost
            let activeCostEst = activeEst?.activeCostEst
            let activeTokEst = activeEst?.activeTokEst

            // Case 1: Warm-start (historical prior available)
            if let priorCost = effectivePriorCost, priorCost.isFinite, priorCost > 0 {
                guard let live = liveSample, let est = activeEst, let activeCost = activeCostEst, activeCost.isFinite, live.u >= Self.warmMinUsed else {
                    return priorOnlyResult(flushPayload)
                }

                // Regime-shift bypass requires a sufficiently wide multi-point slope (`span >= shiftMinSpan`),
                // adaptive span-scaled thresholds (`1.45 + 0.01/span`, `max(0.4, 0.68 - 0.01/span)`),
                // and directional agreement between `k_act` and `k_c` (unless cross-device offset is detected).
                if let slope = slopeCost, slope.isFinite {
                    if est.span >= Self.shiftMinSpan
                        && live.u >= Self.shiftMinUsed
                        && live.requests >= Self.shiftMinReqs {
                        let margin = 0.01 / est.span
                        let effectiveHigh = Self.shiftHighRatio + margin
                        let effectiveLow = max(0.4, Self.shiftLowRatio - margin)
                        let actRatio = activeCost / priorCost
                        let actHigh = actRatio.isFinite && actRatio > effectiveHigh
                        let actLow = actRatio.isFinite && actRatio < effectiveLow
                        let sameDirection: Bool = {
                            if est.isOffset { return true }
                            guard let kCum = est.kCumCost, kCum.isFinite, kCum > 0 else { return false }
                            let cumRatio = kCum / priorCost
                            if actHigh { return cumRatio > effectiveHigh }
                            if actLow { return cumRatio < effectiveLow }
                            return false
                        }()
                        if (actHigh || actLow) && sameDirection {
                            let estTokens = Self.safeRoundedInt(activeTokEst ?? Double(effectivePriorTokens ?? 0), fallback: effectivePriorTokens ?? 0)
                            return (
                                QuotaCapacityEstimate(
                                    fullCostUSD: max(activeCost, live.costUSD),
                                    fullTokens: max(estTokens, live.tokens),
                                    isBlendedWithPrior: false,
                                    usedPriorOnly: false,
                                    sampleCount: sampleCount
                                ),
                                flushPayload
                            )
                        }
                    }
                } else if (activeCost / priorCost) < Self.shiftLowRatio {
                    // Without a multi-point slope, a raw cost/u ratio far below prior is the classic
                    // cross-device offset signature (high account u, low local spend): stay anchored to prior.
                    return (
                        QuotaCapacityEstimate(
                            fullCostUSD: max(priorCost, live.costUSD),
                            fullTokens: max(effectivePriorTokens ?? 0, live.tokens),
                            isBlendedWithPrior: true,
                            usedPriorOnly: false,
                            sampleCount: sampleCount
                        ),
                        flushPayload
                    )
                }

                // Empirical Bayes shrinkage toward prior: weight grows smoothly with u,
                // capped when only a single-point ratio (no multi-point slope yet) is available.
                let rawW = live.u / (live.u + Self.priorShrinkU0)
                let w = (slopeCost != nil) ? rawW : min(rawW, 0.35)
                let blendedCost = w * activeCost + (1.0 - w) * priorCost
                let priorTok = Double(effectivePriorTokens ?? 0)
                let blendedTok: Double
                if priorTok > 0, let activeTok = activeTokEst, activeTok.isFinite {
                    blendedTok = w * activeTok + (1.0 - w) * priorTok
                } else if let activeTok = activeTokEst, activeTok.isFinite {
                    blendedTok = activeTok
                } else {
                    blendedTok = priorTok
                }

                return (
                    QuotaCapacityEstimate(
                        fullCostUSD: max(blendedCost.isFinite ? blendedCost : priorCost, live.costUSD),
                        fullTokens: max(Self.safeRoundedInt(blendedTok, fallback: effectivePriorTokens ?? 0), live.tokens),
                        isBlendedWithPrior: true,
                        usedPriorOnly: false,
                        sampleCount: sampleCount
                    ),
                    flushPayload
                )
            }

            // Case 2: Cold-start (no historical prior yet)
            if let live = liveSample, let activeCost = activeCostEst, activeCost.isFinite {
                let qualifies = (live.u >= Self.coldMinUsed && live.requests >= Self.coldMinReqs)
                    || live.u >= Self.soloMinUsed
                if qualifies {
                    let estTokens = Self.safeRoundedInt(activeTokEst ?? 0, fallback: 0)
                    return (
                        QuotaCapacityEstimate(
                            fullCostUSD: max(activeCost, live.costUSD),
                            fullTokens: max(estTokens, live.tokens),
                            isBlendedWithPrior: false,
                            usedPriorOnly: false,
                            sampleCount: sampleCount
                        ),
                        flushPayload
                    )
                }
            }

            return (nil, flushPayload)
        }

        if let (payload, generation) = pendingSave {
            persist(payload: payload, generation: generation)
        }

        return estimate
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }

    private static func safeRoundedInt(_ value: Double, fallback: Int = 0) -> Int {
        guard value.isFinite else { return fallback }
        let rounded = value.rounded()
        if rounded >= Double(Int.max) { return Int.max }
        if rounded <= Double(Int.min) { return Int.min }
        return Int(rounded)
    }

    public static func thinSamples(_ samples: [Sample], limit: Int) -> [Sample] {
        guard samples.count > limit, limit >= 2 else { return samples }
        var out: [Sample] = [samples[0]]
        let inner = limit - 2
        let lastIdx = samples.count - 1
        if inner > 0 {
            for i in 1...inner {
                let rawIdx = Double(i * lastIdx) / Double(inner + 1)
                let idx = min(lastIdx, max(0, safeRoundedInt(rawIdx, fallback: 0)))
                let item = samples[idx]
                if item != out.last {
                    out.append(item)
                }
            }
        }
        if samples[lastIdx] != out.last {
            out.append(samples[lastIdx])
        }
        return out
    }

    /// Returns `true` when safe to persist back to disk; returns `false` on symlink/transient read errors or future schema.
    private func ensureLoaded() -> Bool {
        if let already = state.withLock({ s -> Bool? in
            s.loaded ? (!s.readOnlyFutureVersion && fileURL != nil) : nil
        }) {
            return already
        }

        guard let fileURL else {
            state.withLock { $0.loaded = true }
            return false
        }

        return ioState.withLock { _ in
            if let already = state.withLock({ s -> Bool? in
                s.loaded ? !s.readOnlyFutureVersion : nil
            }) {
                return already
            }

            let loadResult: VersionedJSONLoadResult<StorageFile> = VersionedJSONFileStore.load(
                from: fileURL,
                supportedVersion: 1,
                now: Date(),
                dateDecodingStrategy: .deferredToDate
            )

            return state.withLock { s in
                switch loadResult {
                case .empty:
                    s.loaded = true
                    return true
                case .loaded(let decoded):
                    s.windows = decoded.windows
                    s.loaded = true
                    return true
                case .futureVersion:
                    s.readOnlyFutureVersion = true
                    s.loaded = true
                    return false
                case .unreadable:
                    return false
                }
            }
        }
    }

    private func persist(payload: StorageFile, generation: UInt64) {
        guard let fileURL,
              let data = VersionedJSONFileStore.encode(payload, dateEncodingStrategy: .deferredToDate) else {
            return
        }

        _ = ioState.withLock { lastPersisted -> Bool in
            if generation < lastPersisted {
                return false
            }
            guard VersionedJSONFileStore.saveData(data, to: fileURL) else {
                return false
            }
            lastPersisted = generation
            return true
        }
    }
}
