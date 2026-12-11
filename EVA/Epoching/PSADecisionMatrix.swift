//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

//
//  PSADecisionMatrix.swift
//  EVA
//
//  Fast channel × epoch review before category averaging. Channel Health on
//  the left is recording-wide when available; each cell combines fast local
//  evidence, a channel prior, and aggregate epoch health. Explicit operator
//  decisions always win.
//

import AppKit
import SwiftUI

nonisolated enum PSACellDecision: String, CaseIterable, Sendable {
    case automatic = "Automatic"
    case keep = "Keep"
    case interpolate = "Interpolate"
}

nonisolated enum PSAEpochDecision: String, CaseIterable, Sendable {
    case automatic = "Automatic"
    case keep = "Keep Epoch"
    case reject = "Reject Epoch"
}

nonisolated enum PSAChannelPriorKind: Sendable {
    case segmentMedian
    case fastRecording
    case fullRecording
}

nonisolated struct PSADecisionCellID: Hashable, Sendable {
    var channelIndex: Int
    var epochIndex: Int
}

nonisolated enum PSAMatrixHealthHoverTarget: Equatable {
    case channel(Int)
    case epoch(Int)
}

/// Uses the same content coordinates as the canvas, including pinned rails in
/// Detail. No transparent per-cell views or tracking areas are needed.
nonisolated struct PSAMatrixHealthHoverLayout: Equatable {
    var channels: [Int]
    var epochs: [Int]
    var gridOrigin: CGPoint
    var cellSize: CGSize
    var channelHealthBounds: CGRect
    var epochHealthBounds: CGRect

    /// Converts a pointer position in canvas coordinates into a health-rail target.
    /// Displayed rows/columns map through the sorted index arrays; outside the rails returns nil.
    func target(at point: CGPoint) -> PSAMatrixHealthHoverTarget? {
        guard cellSize.width > 0, cellSize.height > 0 else { return nil }
        if channelHealthBounds.contains(point) {
            let row = Int(floor((point.y - gridOrigin.y) / cellSize.height))
            return channels.indices.contains(row) ? .channel(channels[row]) : nil
        }
        if epochHealthBounds.contains(point) {
            let column = Int(floor((point.x - gridOrigin.x) / cellSize.width))
            return epochs.indices.contains(column) ? .epoch(epochs[column]) : nil
        }
        return nil
    }
}

nonisolated struct PSACategoryEpochSummary: Identifiable, Sendable {
    var category: String
    var sourceCodes: [String]
    var kept: Int
    var total: Int
    var id: String { category }
}

nonisolated struct PSARejectionReasonSummary: Identifiable, Sendable {
    var reason: String
    var count: Int
    var id: String { reason }
}

nonisolated struct PSAArtifactEventDetail: Identifiable, Sendable {
    var eventID: String
    var label: String
    var code: String
    var relativeTimeSeconds: Double
    var durationSeconds: Double = 0
    var hasCorrection: Bool
    var isCorrected: Bool
    var method: String?
    var inputRMSMicrovolts: Float?
    var outputRMSMicrovolts: Float?
    var rmsChangeFraction: Float?

    var id: String { eventID }
    /// Distinguishes a correction actually applied from one merely available but disabled.
    var correctionState: PSAArtifactCorrectionState {
        isCorrected ? .corrected : (hasCorrection ? .disabled : .uncorrected)
    }
}

nonisolated enum PSAArtifactCorrectionState: Int {
    case corrected, disabled, uncorrected
}

nonisolated struct PSAArtifactCorrectionSummary {
    var corrected = 0
    var uncorrected = 0
    var disabled = 0
    var affectedEpochs = 0
    /// Total unique events represented by the three mutually exclusive correction counts.
    var eventCount: Int { corrected + uncorrected + disabled }
    /// Builds a short status from the nonzero counts, with a separate empty-state message.
    var statusText: String {
        guard eventCount > 0 else { return "No artifact events recorded" }
        return [(corrected, "corrected"), (uncorrected, "uncorrected"), (disabled, "correction disabled")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }
}

/// The canvas, legend, and hover explanation share one icon vocabulary.
nonisolated enum PSAEpochStatusIcon: String, CaseIterable {
    case ocular = "eye.fill"
    case correctedOcular = "eye.circle.fill"
    case cardiac = "waveform.path.ecg"
    case gradient = "bolt.fill"
    case timing = "clock.badge.exclamationmark"
    case exclusion = "xmark"
    case otherArtifact = "exclamationmark.triangle.fill"

    /// Human-readable label for the artifact/rejection symbol drawn above an epoch.
    var title: String {
        switch self {
        case .ocular: return "Blink / eye movement"
        case .correctedOcular: return "Corrected ocular artifact"
        case .cardiac: return "Cardiac / BCG artifact"
        case .gradient: return "MRI / gradient artifact"
        case .timing: return "Timing / marker issue"
        case .exclusion: return "Other epoch exclusion"
        case .otherArtifact: return "Other artifact"
        }
    }

    /// Explains the reason represented by this icon for accessibility and hover help.
    var explanation: String {
        switch self {
        case .ocular: return "An eye blink or eye movement is associated with this epoch."
        case .correctedOcular: return "Ocular artifact correction was applied; this is not proof that all residual artifact is gone."
        case .cardiac: return "A cardiac, pulse, or ballistocardiogram artifact is associated with this epoch."
        case .gradient: return "An MRI or gradient artifact is associated with this epoch."
        case .timing: return "An epoch timing marker is missing or has a timing issue."
        case .exclusion: return "The epoch is excluded by a manual decision, health threshold, or interpolation constraint."
        case .otherArtifact: return "An artifact event is associated with this epoch."
        }
    }
}

nonisolated enum PSAChannelMatrixOrder: String, CaseIterable, Identifiable {
    case number = "Channel number"
    case goodness = "Overall goodness"
    var id: String { rawValue }
}

nonisolated enum PSAEpochMatrixOrder: String, CaseIterable, Identifiable {
    case acquisition = "Acquisition"
    case category = "Category"
    case goodness = "Epoch goodness"
    case rejectedFirst = "Rejected first"
    var id: String { rawValue }
}

private nonisolated struct PSAFastSegmentSummary: Sendable {
    var evidence: EpochBadChannelDetector.Evidence?
    var finiteFraction: Double
    var rms: Double
    var p95Abs: Double
    var p99Abs: Double
    var maxAbs: Double
    var differenceRMS: Double
    var flatlineFraction: Double
    var clippingFraction: Double
    var excessKurtosis: Double
}

private nonisolated final class PSAScanProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = 0

    /// Increments shared parallel-work progress under a lock and returns the new count.
    /// The defer statement releases the lock on every exit from this function.
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        completed += 1
        return completed
    }
}

private nonisolated struct PSAFastScanRow: Sendable {
    var rawEvidence: [EpochBadChannelDetector.Evidence?]
    var reviewEvidence: [EpochBadChannelDetector.Evidence?]
    var goodnessScores: [Int]
    var referenceChannels: [Int]
}

/// Prepared inputs for review, separated from the actor-owned editable model below.
/// Channel/epoch indices identify signal data; rendered row/column positions can
/// change with sorting and filtering and must not be used as replacement identities.
nonisolated struct PSADecisionMatrixPreparation: Sendable {
    /// The only retained sample buffer. Review-domain samples are produced one
    /// epoch at a time while scanning, then discarded; a selected cell's trace
    /// is reconstructed on demand from this source.
    var sourceSignal: MFFSignalData
    /// Compatibility/readability alias for metadata-only users. This does not
    /// create or retain a second sample buffer.
    var signal: MFFSignalData { sourceSignal }
    var segments: [EpochSegment]
    /// Evidence in the representation the operator reviews (reference and
    /// baseline settings applied).
    var evidence: [[EpochBadChannelDetector.Evidence?]] // epoch, then channel
    /// Pre-reference/pre-baseline evidence retained so correction cannot hide a
    /// DC displacement or allow one bad cell to poison its epoch's reference.
    var rawEvidence: [[EpochBadChannelDetector.Evidence?]]
    /// Channels admitted to each epoch's provisional average reference.
    var referenceChannelsByEpoch: [[Int]]
    var appliesAverageReference: Bool
    var appliesBaselineCorrection: Bool
    /// Geometry-only value computed once, rather than once per epoch decision
    /// (or, historically, once per painted cell).
    var spatialAdjacencyRadius: Double
    /// Abbreviated per-channel/per-epoch health. Unlike the absolute extrema
    /// detector, this uses robust within-epoch cross-channel baselines.
    var localFastGoodnessScores: [[Int]]
    var epochGoodnessScores: [Int]
    /// Aggregate channel quality across only the epochs in this matrix. Used as
    /// an explicitly-labelled fallback when full-recording Channel Health has
    /// not been run; never presented as recording-wide evidence.
    var epochSetChannelGoodnessScores: [Int]
    var detectorSuggestions: Set<PSADecisionCellID>
    var recordingChannelGoodness: [Int: Int]
    var thresholds: EpochBadChannelThresholds
    var electrodePositions: [Int: SIMD3<Double>]
    var globallyBadChannels: Set<Int>
    var suggestedRejectedEpochReasons: [Int: [String]]
    var artifactEventsByEpoch: [Int: [PSAArtifactEventDetail]]

    /// Returns valid configured amplitude limits, or the default −150…150 µV range.
    var amplitudeBounds: ClosedRange<Double> {
        guard thresholds.minMicrovolts.isFinite, thresholds.maxMicrovolts.isFinite,
              thresholds.minMicrovolts < thresholds.maxMicrovolts else { return -150...150 }
        return thresholds.minMicrovolts...thresholds.maxMicrovolts
    }

    /// Review cutoffs classify the retained raw AND reviewed evidence. The
    /// reference, baseline and health scores remain the evidence originally
    /// presented to the operator; this does not change processing parameters.
    /// Reuses the initial suggestions when bounds are unchanged. Otherwise rechecks
    /// raw and reviewed amplitude evidence while retaining detector-only findings
    /// and globally bad channels, so changing amplitude does not erase other evidence.
    func rethresholdedDetectorSuggestions(amplitudeRange: ClosedRange<Double>) -> Set<PSADecisionCellID> {
        guard amplitudeRange != amplitudeBounds else { return detectorSuggestions }
        var limits = thresholds
        limits.minMicrovolts = amplitudeRange.lowerBound
        limits.maxMicrovolts = amplitudeRange.upperBound
        var suggestions = Set<PSADecisionCellID>()
        for epoch in segments.indices {
            for channel in 0..<signal.numberOfChannels {
                let id = PSADecisionCellID(channelIndex: channel, epochIndex: epoch)
                let raw = rawEvidence[epoch][channel]
                let reviewed = evidence[epoch][channel]
                // A detector-only suggestion that the stored extrema cannot
                // explain must not be silently cleared by amplitude editing.
                let independentSuggestion = detectorSuggestions.contains(id)
                    && raw?.exceeds(thresholds) != true && reviewed?.exceeds(thresholds) != true
                if globallyBadChannels.contains(channel) || independentSuggestion
                    || raw?.exceeds(limits) == true || reviewed?.exceeds(limits) == true {
                    suggestions.insert(id)
                }
            }
        }
        return suggestions
    }

    /// Prepares immutable per-epoch measurements and health scores for interactive review.
    /// Each worker summarizes one epoch, optionally after reference/baseline adjustment;
    /// it stores measurements rather than a second recording-sized sample buffer.
    /// The returned evidence lets sliders update decisions without rescanning all samples.
    static func make(
        signal: MFFSignalData,
        segments: [EpochSegment],
        thresholds: EpochBadChannelThresholds,
        detectorSegments: [Int: [Int]],
        recordingChannelGoodness: [Int: Int],
        baseSettings: ChannelBaseMetricSettings = .defaults,
        electrodePositions: [Int: SIMD3<Double>],
        globallyBadChannels: Set<Int>,
        averageReference: Bool = false,
        baselineCorrect: Bool = false,
        segmentHealthGoodnessScores: [Int],
        suggestedRejectedEpochReasons: [Int: [String]] = [:],
        artifactEventsByEpoch: [Int: [PSAArtifactEventDetail]] = [:],
        progress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil
    ) -> Self {
        let emptyEvidence = [EpochBadChannelDetector.Evidence?](
            repeating: nil, count: signal.numberOfChannels
        )
        var scanRows = [PSAFastScanRow](repeating: PSAFastScanRow(
            rawEvidence: emptyEvidence,
            reviewEvidence: emptyEvidence,
            goodnessScores: [Int](repeating: 0, count: signal.numberOfChannels),
            referenceChannels: []
        ), count: segments.count)
        let progressCounter = PSAScanProgressCounter()
        scanRows.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let output = buffer.baseAddress!
            evaConcurrentPerform(iterations: segments.count) { epochIndex in
                let segment = segments[epochIndex]
                let range = segment.startSample..<(segment.endSample + 1)
                var rawSummaries = [PSAFastSegmentSummary?](repeating: nil, count: signal.numberOfChannels)
                for channelIndex in signal.data.indices {
                    rawSummaries[channelIndex] = fastSummary(in: signal.data[channelIndex], range: range)
                }
                let rawScores = fastGoodnessScores(summaries: rawSummaries, settings: baseSettings)
                // This first pass is deliberately conservative. It protects the
                // common average from channels already showing absolute-limit,
                // finite-data, or strongly relative abnormalities.
                let referenceChannels = signal.data.indices.filter { channel in
                    guard !globallyBadChannels.contains(channel),
                          recordingChannelGoodness[channel, default: 100] >= 45,
                          rawSummaries[channel] != nil,
                          rawSummaries[channel]?.finiteFraction == 1,
                          rawSummaries[channel]?.evidence?.exceeds(thresholds) != true else { return false }
                    return rawScores[channel] >= 45
                }
                let mean = averageReference
                    ? referenceMean(signal: signal, range: range, channels: referenceChannels)
                    : nil
                var reviewSummaries = [PSAFastSegmentSummary?](repeating: nil, count: signal.numberOfChannels)
                for channelIndex in signal.data.indices {
                    let samples = reviewedSamples(
                        signal: signal,
                        segment: segment,
                        channel: channelIndex,
                        referenceMean: mean,
                        baselineCorrect: baselineCorrect
                    )
                    reviewSummaries[channelIndex] = fastSummary(
                        in: samples, range: samples.indices
                    )
                }
                let reviewScores = fastGoodnessScores(summaries: reviewSummaries, settings: baseSettings)
                let combinedScores = zip(rawScores, reviewScores).map { min($0.0, $0.1) }
                (output + epochIndex).pointee = PSAFastScanRow(
                    rawEvidence: rawSummaries.map { $0?.evidence },
                    reviewEvidence: reviewSummaries.map { $0?.evidence },
                    goodnessScores: combinedScores,
                    referenceChannels: referenceChannels
                )
                progress?(progressCounter.increment(), segments.count)
            }
        }
        let rows = scanRows.map(\.reviewEvidence)
        let rawRows = scanRows.map(\.rawEvidence)
        let localScores = scanRows.map(\.goodnessScores)
        var suggestions = Set<PSADecisionCellID>()
        for epochIndex in segments.indices {
            for channelIndex in signal.data.indices {
                if globallyBadChannels.contains(channelIndex)
                    || rows[epochIndex][channelIndex]?.exceeds(thresholds) == true
                    || rawRows[epochIndex][channelIndex]?.exceeds(thresholds) == true {
                    suggestions.insert(.init(channelIndex: channelIndex, epochIndex: epochIndex))
                }
            }
        }
        for (channelIndex, oneBasedEpochs) in detectorSegments {
            for number in oneBasedEpochs where segments.indices.contains(number - 1) {
                suggestions.insert(.init(channelIndex: channelIndex, epochIndex: number - 1))
            }
        }
        // Epoch quality comes from EVA's regular Segment Health analysis. The
        // abbreviated scan above exists only to answer the different question
        // "which channel is bad in this epoch?"; averaging those channel scores
        // into a second competing epoch-health metric caused the two workflows
        // to disagree.
        let epochGoodnessScores = segments.indices.map { index in
            segmentHealthGoodnessScores.indices.contains(index)
                ? segmentHealthGoodnessScores[index] : 100
        }
        let epochSetChannelGoodnessScores = (0..<signal.numberOfChannels).map { channel in
            median(localScores.compactMap { $0.indices.contains(channel) ? Double($0[channel]) : nil }, fallback: 100)
        }
        return Self(
            sourceSignal: signal,
            segments: segments,
            evidence: rows,
            rawEvidence: rawRows,
            referenceChannelsByEpoch: scanRows.map(\.referenceChannels),
            appliesAverageReference: averageReference,
            appliesBaselineCorrection: baselineCorrect,
            spatialAdjacencyRadius: psaSpatialAdjacencyRadius(positions: electrodePositions),
            localFastGoodnessScores: localScores,
            epochGoodnessScores: epochGoodnessScores,
            epochSetChannelGoodnessScores: epochSetChannelGoodnessScores,
            detectorSuggestions: suggestions,
            recordingChannelGoodness: recordingChannelGoodness,
            thresholds: thresholds,
            electrodePositions: electrodePositions,
            globallyBadChannels: globallyBadChannels,
            suggestedRejectedEpochReasons: suggestedRejectedEpochReasons,
            artifactEventsByEpoch: artifactEventsByEpoch
        )
    }

    /// Checks the input identities/settings that determine whether this review can be reused.
    /// A mismatch requires fresh preparation rather than applying decisions to stale epochs.
    func matchesCurrentReviewInputs(
        signal: MFFSignalData,
        segments currentSegments: [EpochSegment],
        averageReference: Bool,
        baselineCorrect: Bool,
        globallyBadChannels currentGloballyBad: Set<Int>,
        thresholds currentThresholds: EpochBadChannelThresholds
    ) -> Bool {
        sourceSignal.dataRevision == signal.dataRevision
            && segments.map(\.id) == currentSegments.map(\.id)
            && appliesAverageReference == averageReference
            && appliesBaselineCorrection == baselineCorrect
            && globallyBadChannels == currentGloballyBad
            && thresholds == currentThresholds
    }

    /// Builds one average-reference waveform from the chosen donor channels in this epoch.
    /// An empty donor list or nonpositive epoch length has no reference and returns nil.
    private static func referenceMean(
        signal: MFFSignalData, range: Range<Int>, channels: [Int]
    ) -> [Float]? {
        guard !channels.isEmpty, range.count > 0 else { return nil }
        var mean = [Float](repeating: 0, count: range.count)
        for channel in channels where signal.data.indices.contains(channel) {
            let samples = signal.data[channel]
            guard range.upperBound <= samples.count else { continue }
            for (offset, sample) in range.enumerated() { mean[offset] += samples[sample] }
        }
        let divisor = Float(channels.count)
        for index in mean.indices { mean[index] /= divisor }
        return mean
    }

    /// Copies one channel’s epoch samples, then applies the optional reference waveform
    /// and finite prestimulus baseline mean. Invalid channel/sample bounds return an empty array.
    private static func reviewedSamples(
        signal: MFFSignalData,
        segment: EpochSegment,
        channel: Int,
        referenceMean: [Float]?,
        baselineCorrect: Bool
    ) -> [Float] {
        let range = segment.startSample..<(segment.endSample + 1)
        guard signal.data.indices.contains(channel), range.lowerBound >= 0,
              range.upperBound <= signal.data[channel].count else { return [] }
        let source = signal.data[channel]
        var values = [Float]()
        values.reserveCapacity(range.count)
        for (offset, sample) in range.enumerated() {
            values.append(source[sample] - (referenceMean?[offset] ?? 0))
        }
        if baselineCorrect {
            let count = min(max(segment.stimulusOffsetSamples, 0), values.count)
            if count > 0 {
                let baseline = values[..<count].reduce(0) { $0 + Double($1) } / Double(count)
                if baseline.isFinite {
                    let correction = Float(baseline)
                    for index in values.indices { values[index] -= correction }
                }
            }
        }
        return values
    }

    /// Summarizes finite samples into amplitude, derivative, flatness, and distribution evidence.
    /// Nonfinite values break derivative continuity. Fewer than two input samples returns nil;
    /// an all-nonfinite interval instead produces a summary with zero finite fraction.
    private static func fastSummary(in channel: [Float], range: Range<Int>) -> PSAFastSegmentSummary? {
        guard range.count > 1, range.lowerBound >= 0, range.upperBound <= channel.count else { return nil }
        var values = [Double]()
        var absValues = [Double]()
        var differences = [Double]()
        values.reserveCapacity(range.count)
        absValues.reserveCapacity(range.count)
        differences.reserveCapacity(range.count - 1)
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var maxSlope = 0.0
        var maxAcceleration = 0.0
        var previousValue: Double?
        var previousSlope: Double?
        var sumSquares = 0.0
        var nonFinite = 0

        for sample in range {
            let value = Double(channel[sample])
            guard value.isFinite else {
                nonFinite += 1
                previousValue = nil
                previousSlope = nil
                continue
            }
            values.append(value)
            absValues.append(abs(value))
            sumSquares += value * value
            minimum = min(minimum, value)
            maximum = max(maximum, value)
            if let previousValue {
                let slope = abs(value - previousValue)
                differences.append(slope)
                maxSlope = max(maxSlope, slope)
                if let previousSlope { maxAcceleration = max(maxAcceleration, abs(slope - previousSlope)) }
                previousSlope = slope
            }
            previousValue = value
        }
        guard !values.isEmpty else {
            return PSAFastSegmentSummary(
                evidence: nil, finiteFraction: 0, rms: 0, p95Abs: 0, p99Abs: 0,
                maxAbs: 0, differenceRMS: 0, flatlineFraction: 1,
                clippingFraction: 0, excessKurtosis: 0
            )
        }
        absValues.sort()
        let p95 = SignalStatistics.percentile(absValues, fraction: 0.95)
        let p99 = SignalStatistics.percentile(absValues, fraction: 0.99)
        let maxAbs = absValues.last ?? 0
        let rms = sqrt(sumSquares / Double(values.count))
        let differenceRMS = differences.isEmpty
            ? 0 : sqrt(differences.reduce(0) { $0 + $1 * $1 } / Double(differences.count))
        let flatlineThreshold = max(p95 * 0.0001, 1e-7)
        let flatlineFraction = differences.isEmpty ? 1
            : Double(differences.filter { $0 <= flatlineThreshold }.count) / Double(differences.count)
        let mean = values.reduce(0, +) / Double(values.count)
        var m2 = 0.0
        var m4 = 0.0
        for value in values {
            let delta = value - mean
            let squared = delta * delta
            m2 += squared
            m4 += squared * squared
        }
        m2 /= Double(values.count)
        m4 /= Double(values.count)
        return PSAFastSegmentSummary(
            evidence: .init(
                minimumMicrovolts: minimum,
                maximumMicrovolts: maximum,
                maximumSlopeMicrovoltsPerSample: maxSlope,
                maximumAccelerationMicrovoltsPerSample: maxAcceleration
            ),
            finiteFraction: Double(values.count) / Double(values.count + nonFinite),
            rms: rms,
            p95Abs: p95,
            p99Abs: p99,
            maxAbs: maxAbs,
            differenceRMS: differenceRMS,
            flatlineFraction: flatlineFraction,
            clippingFraction: HealthScoring.clippingFraction(absValues: absValues, maxAbs: maxAbs),
            excessKurtosis: m2 > 1e-18 ? m4 / (m2 * m2) - 3 : 0
        )
    }

    /// Converts channel summaries into 0…100 health scores using enabled metric weights
    /// and robust across-channel reference values. Missing summaries receive zero.
    private static func fastGoodnessScores(
        summaries: [PSAFastSegmentSummary?], settings: ChannelBaseMetricSettings
    ) -> [Int] {
        let valid = summaries.compactMap { $0 }
        let medianP95 = medianDouble(valid.map(\.p95Abs), fallback: 1)
        let medianP99 = medianDouble(valid.map(\.p99Abs), fallback: 1)
        let medianDerivative = medianDouble(
            valid.map { $0.differenceRMS / max($0.rms, 1e-9) }, fallback: 1
        )
        return summaries.map { summary in
            guard let summary else { return 0 }
            var weighted = 0.0
            var weight = 0.0
            /// Adds one enabled score and its weight to the weighted average accumulators.
            func add(_ score: Double, _ metricWeight: Double) {
                weighted += score * metricWeight
                weight += metricWeight
            }
            if settings.finiteEnabled {
                add(HealthScoring.scoreLowerBound(summary.finiteFraction, green: settings.finiteGreen, red: settings.finiteRed), settings.finiteWeight)
            }
            if settings.amplitudeEnabled {
                let score = summary.rms <= 1e-12 || summary.p95Abs <= 1e-12 ? 0
                    : HealthScoring.scoreTwoSidedRatio(summary.p95Abs / medianP95, green: settings.amplitudeGreen, red: settings.amplitudeRed)
                add(score, settings.amplitudeWeight)
            }
            if settings.burstEnabled {
                add(HealthScoring.scoreUpperRatio(summary.maxAbs / max(medianP99, 1e-9), green: settings.burstGreen, red: settings.burstRed), settings.burstWeight)
            }
            if settings.flatlineEnabled {
                add(HealthScoring.scoreUpperFraction(summary.flatlineFraction, green: settings.flatlineGreen, red: settings.flatlineRed), settings.flatlineWeight)
            }
            if settings.clippingEnabled {
                add(HealthScoring.scoreUpperFraction(summary.clippingFraction, green: settings.clippingGreen, red: settings.clippingRed), settings.clippingWeight)
            }
            if settings.fastNoiseEnabled {
                let derivativeRatio = summary.differenceRMS / max(summary.rms, 1e-9)
                add(HealthScoring.scoreUpperRatio(derivativeRatio / max(medianDerivative, 1e-9), green: settings.fastNoiseGreen, red: settings.fastNoiseRed), settings.fastNoiseWeight)
            }
            add(HealthScoring.scoreUpperRatio(max(summary.excessKurtosis, 0), green: 5, red: 20), 1)
            return Int((100 * (weight > 0 ? weighted / weight : 0)).rounded())
        }
    }

    /// Takes the median of finite values and rounds it to an integer; uses fallback when empty.
    private static func median(_ values: [Double], fallback: Int) -> Int {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return fallback }
        let middle = sorted.count / 2
        let value = sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return Int(value.rounded())
    }

    /// Takes the median of finite positive values for a normalization scale.
    /// Zero/negative values cannot supply that scale, so an empty set uses fallback.
    private static func medianDouble(_ values: [Double], fallback: Double) -> Double {
        let sorted = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return fallback }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// Returns a reason an epoch cannot be safely interpolated, or nil when checks pass.
/// Checks geometry, donor count, the total bad-channel limit, and connected bad-channel
/// clusters. This assesses feasibility; it does not calculate replacement samples.
private nonisolated func psaInterpolationFeasibilityReason(
    bad: Set<Int>,
    channelCount: Int,
    positions: [Int: SIMD3<Double>],
    globallyBad: Set<Int>,
    maximumInterpolatedChannels: Int,
    adjacencyRadius: Double
) -> String? {
    guard !bad.isEmpty else { return nil }
    let missingPositions = bad.filter { positions[$0] == nil }
    if !missingPositions.isEmpty {
        return "Missing electrode positions for \(missingPositions.count) interpolation target\(missingPositions.count == 1 ? "" : "s")"
    }
    let donors = (0..<channelCount).filter {
        !bad.contains($0) && !globallyBad.contains($0) && positions[$0] != nil
    }
    if donors.count < 4 { return "Too few positioned donor channels for interpolation" }
    let allowed = maximumInterpolatedChannels
    if bad.count > allowed {
        return "\(bad.count) channels require interpolation; the configured limit is \(allowed)"
    }

    let positioned = bad.compactMap { channel -> (Int, SIMD3<Double>)? in
        positions[channel].map { (channel, $0) }
    }
    guard positioned.count > 1 else { return nil }
    var remaining = Set(positioned.map(\.0))
    var largest = 0
    while let seed = remaining.first {
        remaining.remove(seed)
        var stack = [seed]
        var size = 0
        while let current = stack.popLast() {
            size += 1
            guard let point = positions[current] else { continue }
            let neighbors = remaining.filter { neighbor in
                guard let other = positions[neighbor] else { return false }
                return psaSpatialDistance(point, other) <= adjacencyRadius
            }
            remaining.subtract(neighbors)
            stack.append(contentsOf: neighbors)
        }
        largest = max(largest, size)
    }
    let clusterLimit = max(4, Int(ceil(Double(channelCount) * 0.08)))
    return largest >= clusterLimit
        ? "A contiguous cluster of \(largest) bad channels is too broad for reliable interpolation"
        : nil
}

/// Estimates a spatial-neighbor radius from nearest-electrode distances.
/// The sorted middle distance is scaled by 1.75; missing usable pairs use 0.25.
private nonisolated func psaSpatialAdjacencyRadius(
    positions: [Int: SIMD3<Double>]
) -> Double {
    let allPositions = Array(positions.values)
    let nearestDistances = allPositions.compactMap { point -> Double? in
        allPositions.lazy.map { psaSpatialDistance(point, $0) }
            .filter { $0 > 1e-9 }.min()
    }.sorted()
    return nearestDistances.isEmpty
        ? 0.25 : nearestDistances[nearestDistances.count / 2] * 1.75
}

/// Euclidean distance between two electrode positions in their shared coordinate system.
private nonisolated func psaSpatialDistance(
    _ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>
) -> Double {
    let delta = lhs - rhs
    return sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z)
}

@MainActor
@Observable
final class PSADecisionMatrixModel {
    let preparation: PSADecisionMatrixPreparation
    /// Set when the operator runs full Channel Health from this review. Keeping
    /// it outside `preparation` preserves every explicit matrix decision.
    var recordingChannelGoodnessOverride: [Int: Int]? { didSet { invalidateDecisionCache() } }
    var recordingChannelPriorKindOverride: PSAChannelPriorKind? { didSet { invalidateDecisionCache() } }
    /// Recording-wide repairs are already present in source samples. Show them
    /// in blue without scheduling a second interpolation during averaging.
    var recordingInterpolatedChannels = Set<Int>() { didSet { invalidateDecisionCache() } }
    var layout: PSAReviewLayout = .compact

    var inspectedEpoch: Int? {
        selectedCell?.epochIndex ?? (selectedEpochs.count == 1 ? selectedEpochs.first : nil)
    }

    var queueFilter: PSATrialQueueFilter = .rejected

    func queueStatus(for epoch: Int) -> PSATrialQueueFilter {
        if resolvedEpochDecision(epoch) == .reject { return .rejected }
        if epochGoodness(epoch) < 75 || badChannelCount(epoch: epoch) > 0 { return .watch }
        return .good
    }

    func queueEpochs(matching filter: PSATrialQueueFilter) -> [Int] {
        filter == .all ? orderedEpochs : orderedEpochs.filter { queueStatus(for: $0) == filter }
    }

    var channelOrder: PSAChannelMatrixOrder = .number
    var epochOrder: PSAEpochMatrixOrder = .acquisition
    var interpolationHealthThreshold = 55.0 { didSet { invalidateDecisionCache() } }
    var epochRejectionHealthThreshold: Double { didSet { invalidateDecisionCache() } }
    /// A review decision, not an evidence-scan parameter. Changing this never
    /// reruns health calculations or changes either goodness threshold.
    var interpolationChannelLimit: Int { didSet { invalidateDecisionCache() } }
    var amplitudeRange: ClosedRange<Double> {
        didSet {
            cachedDetectorSuggestions = nil
            invalidateDecisionCache()
        }
    }
    var cellOverrides: [PSADecisionCellID: PSACellDecision] = [:] { didSet { invalidateDecisionCache() } }
    var epochOverrides: [Int: PSAEpochDecision] = [:] { didSet { invalidateDecisionCache() } }
    /// An inherited Good label suppresses the automatic health-threshold
    /// rejection. Fresh waveform edits also set explicit epoch overrides, just
    /// like fresh matrix edits; those manual choices take precedence.
    var trustedEpochHealth = Set<Int>() { didSet { invalidateDecisionCache() } }
    var selectedCell: PSADecisionCellID?
    var selectedChannels = Set<Int>()
    var selectedEpochs = Set<Int>()
    var suggestedRejectedEpochReasons: [Int: [String]] { didSet { invalidateDecisionCache() } }
    @ObservationIgnored var psaRejectionSettings: PSAReviewRejectionSettings?
    // Selection and scrolling are frequent. They must not repeat spatial
    // interpolation feasibility checks for every epoch in both windows.
    private var decisionRevision = 0
    @ObservationIgnored private var cachedEpochDecisions: [Int: PSAEpochDecision] = [:]
    @ObservationIgnored private var checkedFeasibility = Set<Int>()
    @ObservationIgnored private var cachedFeasibilityReasons: [Int: String] = [:]
    @ObservationIgnored private var cachedBadChannelCounts: [Int: Int] = [:]
    @ObservationIgnored private var cachedAllArtifactCorrectionSummary: PSAArtifactCorrectionSummary?
    @ObservationIgnored private var cachedDetectorSuggestions: Set<PSADecisionCellID>?

    var automaticDetectorSuggestions: Set<PSADecisionCellID> {
        if let cachedDetectorSuggestions { return cachedDetectorSuggestions }
        let suggestions = preparation.rethresholdedDetectorSuggestions(amplitudeRange: amplitudeRange)
        cachedDetectorSuggestions = suggestions
        return suggestions
    }

    /// Marks derived decisions stale by advancing the revision and clearing cached results.
    /// Selection/display changes do not need this; changes to decision inputs do.
    private func invalidateDecisionCache() {
        decisionRevision &+= 1
        cachedEpochDecisions.removeAll(keepingCapacity: true)
        checkedFeasibility.removeAll(keepingCapacity: true)
        cachedFeasibilityReasons.removeAll(keepingCapacity: true)
        cachedBadChannelCounts.removeAll(keepingCapacity: true)
    }

    let detailColumnWidth: CGFloat

    /// Seeds thresholds and overrides from prepared evidence. Converts the allowed bad-channel
    /// fraction/count into a channel limit and a corresponding epoch-health cutoff.
    init(preparation: PSADecisionMatrixPreparation) {
        self.preparation = preparation
        let font = NSFont.systemFont(ofSize: 8)
        let categories = Set(preparation.segments.map(\.category))
        let labelWidth = categories.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        detailColumnWidth = min(160, max(28, ceil(labelWidth) + 6))
        amplitudeRange = preparation.amplitudeBounds
        suggestedRejectedEpochReasons = preparation.suggestedRejectedEpochReasons
        let threshold = preparation.thresholds
        interpolationChannelLimit = min(preparation.signal.numberOfChannels, max(0,
            threshold.usesAbsoluteBadChannelCount ? threshold.maxBadChannelCount
                : Int(floor(threshold.maxBadChannelFraction * Double(preparation.signal.numberOfChannels)))))
        let tolerated: Int
        if threshold.usesAbsoluteBadChannelCount {
            tolerated = threshold.maxBadChannelCount
        } else {
            let raw = Int((threshold.maxBadChannelFraction * Double(preparation.signal.numberOfChannels)).rounded())
            tolerated = threshold.maxBadChannelFraction > 0 ? max(1, raw) : 0
        }
        let channelCount = max(preparation.signal.numberOfChannels, 1)
        epochRejectionHealthThreshold = max(0, min(100,
            100 * (1 - (Double(tolerated) + 0.5) / Double(channelCount))))
    }

    /// Original channel indices in the selected display order; score ties retain index order.
    var orderedChannels: [Int] {
        let indices = Array(0..<preparation.signal.numberOfChannels)
        switch channelOrder {
        case .number: return indices
        case .goodness:
            return indices.sorted {
                let lhs = displayedChannelGoodness($0)
                let rhs = displayedChannelGoodness($1)
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }
        }
    }

    /// Original epoch indices sorted for display. These are not new epoch identities,
    /// so every canvas interaction must translate its displayed column through this array.
    var orderedEpochs: [Int] {
        switch epochOrder {
        case .acquisition: return Array(preparation.segments.indices)
        case .category:
            return preparation.segments.indices.sorted {
                let lhs = preparation.segments[$0], rhs = preparation.segments[$1]
                let comparison = lhs.category.localizedStandardCompare(rhs.category)
                return comparison == .orderedSame ? $0 < $1 : comparison == .orderedAscending
            }
        case .goodness:
            return preparation.segments.indices.sorted {
                let lhs = epochGoodness($0)
                let rhs = epochGoodness($1)
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }
        case .rejectedFirst:
            // Resolve the final outcome once per epoch, including artifact,
            // interpolation, health, and manual decisions. Health alone does
            // not capture every reason an epoch can be excluded.
            return preparation.segments.indices.map { epoch in
                (epoch: epoch, rejected: resolvedEpochDecision(epoch) == .reject,
                 goodness: epochGoodness(epoch))
            }.sorted { lhs, rhs in
                if lhs.rejected != rhs.rejected { return lhs.rejected }
                if lhs.goodness != rhs.goodness { return lhs.goodness < rhs.goodness }
                return lhs.epoch < rhs.epoch
            }.map(\.epoch)
        }
    }

    /// Whether a recording-level prior has enough entries to cover the channel count.
    var hasRecordingWideChannelHealth: Bool {
        channelPriorKind != .segmentMedian
    }

    /// Whether the available recording prior specifically came from full Channel Health.
    var hasFullRecordingChannelHealth: Bool {
        channelPriorKind == .fullRecording
    }

    /// Identifies the provenance of the active prior, preferring a later recording-wide override.
    var channelPriorKind: PSAChannelPriorKind {
        guard effectiveRecordingChannelGoodness.count >= preparation.signal.numberOfChannels else {
            return .segmentMedian
        }
        return recordingChannelPriorKindOverride ?? .fullRecording
    }

    /// Label that tells readers whether the channel rail represents this epoch set or the recording.
    var channelHealthScopeLabel: String {
        switch channelPriorKind {
        case .fullRecording: return "Overall Channel Health"
        case .fastRecording: return "Fast Recording Health"
        case .segmentMedian: return "Fast Epoch-set Health"
        }
    }

    /// Uses newly adopted recording health when present, otherwise the preparation’s prior.
    private var effectiveRecordingChannelGoodness: [Int: Int] {
        recordingChannelGoodnessOverride ?? preparation.recordingChannelGoodness
    }

    /// Returns the available recording-wide channel score, falling back to its epoch-set median.
    func displayedChannelGoodness(_ channel: Int) -> Int {
        if hasRecordingWideChannelHealth,
           let overall = effectiveRecordingChannelGoodness[channel] { return overall }
        return preparation.epochSetChannelGoodnessScores.indices.contains(channel)
            ? preparation.epochSetChannelGoodnessScores[channel] : 100
    }

    /// Whole-epoch health score with a neutral 100 fallback for an absent index.
    func epochGoodness(_ epoch: Int) -> Int {
        preparation.epochGoodnessScores.indices.contains(epoch)
            ? preparation.epochGoodnessScores[epoch]
            : 100
    }

    /// Event-aware, not channel-specific provenance. An event overlapping
    /// multiple selected epochs is counted once; mixed records use the more
    /// conservative correction status. The all-epochs channel summary is cached.
    /// Counts unique event IDs across the requested epochs (nil means all epochs).
    /// If an event appears with different states, the worst state wins; cached summaries
    /// are invalidated when decision inputs change.
    func artifactCorrectionSummary(for epochs: Set<Int>? = nil) -> PSAArtifactCorrectionSummary {
        if epochs == nil, let cachedAllArtifactCorrectionSummary { return cachedAllArtifactCorrectionSummary }
        var states: [String: PSAArtifactCorrectionState] = [:]
        var summary = PSAArtifactCorrectionSummary()
        for epoch in epochs ?? Set(preparation.segments.indices) {
            let details = preparation.artifactEventsByEpoch[epoch, default: []]
            if !details.isEmpty { summary.affectedEpochs += 1 }
            for detail in details {
                let old = states[detail.eventID] ?? .corrected
                states[detail.eventID] = detail.correctionState.rawValue > old.rawValue ? detail.correctionState : old
            }
        }
        for state in states.values {
            switch state {
            case .corrected: summary.corrected += 1
            case .uncorrected: summary.uncorrected += 1
            case .disabled: summary.disabled += 1
            }
        }
        if epochs == nil { cachedAllArtifactCorrectionSummary = summary }
        return summary
    }

    /// Chooses one representative artifact/rejection icon, prioritizing uncorrected events.
    func epochStatusIcon(for epoch: Int) -> PSAEpochStatusIcon? {
        guard preparation.segments.indices.contains(epoch) else { return nil }
        let details = preparation.artifactEventsByEpoch[epoch, default: []]
        let representative = details.first(where: { !$0.isCorrected }) ?? details.first
        guard representative != nil || resolvedEpochDecision(epoch) == .reject else { return nil }
        let description = representative.map { "\($0.code) \($0.label)" }
            ?? rejectionReasons(for: epoch).joined(separator: " ")
        let text = description.lowercased()
        if ["eye", "blink", "ocular"].contains(where: text.contains) {
            return !details.isEmpty && details.allSatisfy(\.isCorrected) ? .correctedOcular : .ocular
        }
        if ["bcg", "pulse", "cardiac", "ecg", "heart"].contains(where: text.contains) { return .cardiac }
        if ["mri", "gradient"].contains(where: text.contains) { return .gradient }
        if ["timing", "marker"].contains(where: text.contains) { return .timing }
        return details.isEmpty ? .exclusion : .otherArtifact
    }

    /// Explains the selected health rail, score provenance, and relevant decisions.
    /// A blue interpolated marker describes processing status rather than a healthy raw signal.
    func healthHoverSummary(for target: PSAMatrixHealthHoverTarget?) -> String {
        switch target {
        case .epoch(let epoch):
            guard preparation.segments.indices.contains(epoch) else { return "" }
            let segment = preparation.segments[epoch]
            var lines = [
                "Epoch \(epoch + 1) · \(segment.category)",
                "Event flag: \(segment.sourceCode)",
                "Segment Health: \(epochGoodness(epoch))%",
                resolvedEpochDecision(epoch) == .reject ? "Excluded from average" : "Kept for average"
            ]
            if let icon = epochStatusIcon(for: epoch) { lines.append("\(icon.title): \(icon.explanation)") }
            let reasons = rejectionReasons(for: epoch)
            if !reasons.isEmpty { lines.append(reasons.joined(separator: " · ")) }
            lines.append("Interpolation: \(badChannelCount(epoch: epoch)) channels · limit \(interpolationChannelLimit)")
            if let reason = interpolationFeasibilityReason(epoch: epoch) { lines.append(reason) }
            let artifacts = preparation.artifactEventsByEpoch[epoch, default: []]
            if !artifacts.isEmpty {
                let labels = Set(artifacts.map(\.label)).sorted().joined(separator: ", ")
                lines.append("\(labels): \(artifactCorrectionSummary(for: [epoch]).statusText)")
            }
            if epochOverrides[epoch] == .keep {
                lines.append("Manual Keep overrides automatic exclusions.")
            }
            return lines.joined(separator: "\n")
        case .channel(let channel):
            guard (0..<preparation.signal.numberOfChannels).contains(channel) else { return "" }
            let name = preparation.signal.channelNames?.indices.contains(channel) == true
                ? preparation.signal.channelNames?[channel] ?? "Ch \(channel + 1)" : "Ch \(channel + 1)"
            var lines = ["\(name) · \(channelHealthScopeLabel): \(displayedChannelGoodness(channel))%"]
            if recordingInterpolatedChannels.contains(channel) {
                lines.append("Already interpolated in the recording")
            } else {
                let repairs = preparation.segments.indices.filter {
                    resolvedCellDecision(.init(channelIndex: channel, epochIndex: $0)) == .interpolate
                }.count
                lines.append("Planned interpolation: \(repairs) of \(preparation.segments.count) epochs")
            }
            if channelPriorKind == .segmentMedian {
                lines.append("Median channel-in-epoch evidence, not whole-recording Channel Health.")
            }
            lines.append("Artifacts across reviewed epochs: \(artifactCorrectionSummary().statusText)")
            lines.append("Correction status is event/epoch-level, not channel-specific proof.")
            lines.append("Blue indicates interpolation; the health score remains the underlying evidence.")
            return lines.joined(separator: "\n")
        case nil:
            return ""
        }
    }

    /// Local channel-within-epoch health, with a neutral fallback for missing evidence.
    func localGoodness(channel: Int, epoch: Int) -> Double {
        guard preparation.localFastGoodnessScores.indices.contains(epoch),
              preparation.localFastGoodnessScores[epoch].indices.contains(channel) else { return 100 }
        return Double(preparation.localFastGoodnessScores[epoch][channel])
    }

    /// Cells emphasize transient local evidence while retaining a stable
    /// channel prior and a smaller whole-epoch context contribution.
    /// Combines local evidence (60%), channel prior (25%), and epoch health (15%).
    func integratedGoodness(channel: Int, epoch: Int) -> Int {
        Int((0.60 * localGoodness(channel: channel, epoch: epoch)
             + 0.25 * Double(displayedChannelGoodness(channel))
             + 0.15 * Double(epochGoodness(epoch))).rounded())
    }

    /// Adopts sufficiently complete recording-wide health without clearing manual decisions.
    /// Property observers invalidate cached automatic decisions using the new prior.
    func adoptRecordingChannelGoodness(
        _ goodness: [Int: Int], kind: PSAChannelPriorKind = .fullRecording
    ) {
        guard goodness.count >= preparation.signal.numberOfChannels else { return }
        recordingChannelGoodnessOverride = goodness
        recordingChannelPriorKindOverride = kind
    }

    /// Resolves a cell in priority order: explicit choice, already-interpolated recording
    /// channel, then detector suggestion/health threshold. Already corrected channels
    /// are kept to avoid automatically interpolating them a second time.
    func resolvedCellDecision(_ id: PSADecisionCellID) -> PSACellDecision {
        if let explicit = cellOverrides[id], explicit != .automatic { return explicit }
        if recordingInterpolatedChannels.contains(id.channelIndex) { return .keep }
        if automaticDetectorSuggestions.contains(id)
            || Double(integratedGoodness(channel: id.channelIndex, epoch: id.epochIndex)) < interpolationHealthThreshold {
            return .interpolate
        }
        return .keep
    }

    /// Counts interpolated cells in one epoch and caches the count for this decision revision.
    func badChannelCount(epoch: Int) -> Int {
        _ = decisionRevision
        if let count = cachedBadChannelCounts[epoch] { return count }
        let count = (0..<preparation.signal.numberOfChannels).reduce(0) { count, channel in
            count + (resolvedCellDecision(.init(channelIndex: channel, epochIndex: epoch)) == .interpolate ? 1 : 0)
        }
        cachedBadChannelCounts[epoch] = count
        return count
    }

    /// Whether a channel was already corrected recording-wide or needs interpolation in every epoch.
    func isChannelInterpolatedAcrossAllEpochs(_ channel: Int) -> Bool {
        recordingInterpolatedChannels.contains(channel) || (!preparation.segments.isEmpty && preparation.segments.indices.allSatisfy {
            resolvedCellDecision(.init(channelIndex: channel, epochIndex: $0)) == .interpolate
        })
    }

    /// Returns a cached whole-epoch decision, recomputing it after decision inputs change.
    func resolvedEpochDecision(_ epoch: Int) -> PSAEpochDecision {
        // Observe the revision even on a cache hit, so both windows still
        // redraw immediately when a decision or threshold changes.
        _ = decisionRevision
        if let cached = cachedEpochDecisions[epoch] { return cached }
        let decision = uncachedEpochDecision(epoch)
        cachedEpochDecisions[epoch] = decision
        return decision
    }

    /// Resolves an uncached epoch: explicit choice, fixed rejection reason, interpolation
    /// feasibility, trusted health, then health threshold. Manual choices have highest priority.
    private func uncachedEpochDecision(_ epoch: Int) -> PSAEpochDecision {
        if let explicit = epochOverrides[epoch], explicit != .automatic { return explicit }
        if !fixedRejectionReasons(for: epoch).isEmpty { return .reject }
        if interpolationFeasibilityReason(epoch: epoch) != nil { return .reject }
        if trustedEpochHealth.contains(epoch) { return .keep }
        return Double(epochGoodness(epoch)) < epochRejectionHealthThreshold ? .reject : .keep
    }

    /// Exempts this epoch from automatic health-threshold rejection; other rejection rules still apply.
    func trustEpochHealth(_ epoch: Int) {
        trustedEpochHealth.insert(epoch)
    }

    /// Collects distinct explanations for rejecting an epoch. Manual Keep suppresses automatic
    /// reasons; manual Reject has its own reason. A single epoch may have several reasons.
    func rejectionReasons(for epoch: Int) -> [String] {
        if epochOverrides[epoch] == .keep { return [] }
        if epochOverrides[epoch] == .reject { return ["Manual rejection"] }
        var reasons = fixedRejectionReasons(for: epoch)
        if badChannelCount(epoch: epoch) > interpolationChannelLimit {
            reasons.append("Too many bad channels")
        } else if interpolationFeasibilityReason(epoch: epoch) != nil {
            reasons.append("Interpolation infeasible")
        }
        if !trustedEpochHealth.contains(epoch),
           Double(epochGoodness(epoch)) < epochRejectionHealthThreshold {
            reasons.append("Segment Health")
        }
        return Array(Set(reasons)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The live decision and its evidence as displayed alongside the independent health score.
    func rejectionExplanation(for epoch: Int) -> String? {
        guard preparation.segments.indices.contains(epoch), resolvedEpochDecision(epoch) == .reject else { return nil }
        return rejectionReasons(for: epoch).map { reason in
            switch reason {
            case "Segment Health":
                return "Epoch health \(epochGoodness(epoch))% is below the \(epochRejectionHealthThreshold.formatted(.number.precision(.fractionLength(0...2))))% cutoff"
            case "Too many bad channels", "Interpolation infeasible":
                return interpolationFeasibilityReason(epoch: epoch) ?? reason
            default:
                return reason
            }
        }.joined(separator: " · ")
    }

    /// Splits combined fixed reasons and removes the obsolete precomputed channel-count reason.
    /// The current channel limit is evaluated from current decisions instead.
    private func fixedRejectionReasons(for epoch: Int) -> [String] {
        // The build-time count verdict is provisional: the matrix's current
        // cell choices and limit are authoritative. Artifact/timing rules stay.
        suggestedRejectedEpochReasons[epoch, default: []]
            .flatMap { $0.components(separatedBy: " + ") }
            .filter { $0 != "Too many bad channels" }
    }

    /// Rejection-reason counts across all epochs currently under review.
    var rejectionReasonSummaries: [PSARejectionReasonSummary] {
        rejectionReasonSummaries(for: Set(preparation.segments.indices))
    }

    /// Counts each reason among rejected epochs in the optional subset, then sorts by frequency.
    /// Counts can overlap because one rejected epoch can have more than one reason.
    func rejectionReasonSummaries(for epochs: Set<Int>) -> [PSARejectionReasonSummary] {
        var counts: [String: Int] = [:]
        for epoch in epochs where resolvedEpochDecision(epoch) == .reject {
            for reason in rejectionReasons(for: epoch) {
                counts[reason, default: 0] += 1
            }
        }
        return counts.map { .init(reason: $0.key, count: $0.value) }
            .sorted {
                $0.count == $1.count
                    ? $0.reason.localizedStandardCompare($1.reason) == .orderedAscending
                    : $0.count > $1.count
            }
    }

    /// A spatial reconstruction needs positioned donors and becomes unreliable
    /// when the targets form a broad contiguous hole. Manual epoch decisions
    /// remain authoritative, but automatic mode rejects rather than silently
    /// claiming those cells were successfully repaired.
    /// Caches the spatial/count feasibility check for the epoch’s current interpolated cells.
    /// The checked set distinguishes a cached successful nil result from an unchecked epoch.
    func interpolationFeasibilityReason(epoch: Int) -> String? {
        _ = decisionRevision
        if checkedFeasibility.contains(epoch) { return cachedFeasibilityReasons[epoch] }
        let bad = Set((0..<preparation.signal.numberOfChannels).filter {
            resolvedCellDecision(.init(channelIndex: $0, epochIndex: epoch)) == .interpolate
        })
        cachedBadChannelCounts[epoch] = bad.count
        let reason = psaInterpolationFeasibilityReason(
            bad: bad,
            channelCount: preparation.signal.numberOfChannels,
            positions: preparation.electrodePositions,
            globallyBad: preparation.globallyBadChannels,
            maximumInterpolatedChannels: interpolationChannelLimit,
            adjacencyRadius: preparation.spatialAdjacencyRadius
        )
        checkedFeasibility.insert(epoch)
        cachedFeasibilityReasons[epoch] = reason
        return reason
    }

    /// Number of epochs that survive the current automatic and manual decisions.
    var keptEpochCount: Int { preparation.segments.indices.filter { resolvedEpochDecision($0) == .keep }.count }
    /// Number excluded from averaging under the current decisions.
    var rejectedEpochCount: Int { preparation.segments.count - keptEpochCount }

    /// Groups original categories and reports how many epochs remain in each one.
    var categorySummaries: [PSACategoryEpochSummary] {
        let grouped = Dictionary(grouping: preparation.segments.indices) {
            preparation.segments[$0].category
        }
        return grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { category in
            let epochs = grouped[category] ?? []
            return PSACategoryEpochSummary(
                category: category,
                sourceCodes: Set(epochs.map { preparation.segments[$0].sourceCode }).sorted(),
                kept: epochs.filter { resolvedEpochDecision($0) == .keep }.count,
                total: epochs.count
            )
        }
    }

    /// Stores a manual cell choice, or removes it when returning the cell to Automatic.
    func setCellDecision(_ decision: PSACellDecision, for id: PSADecisionCellID) {
        if decision == .automatic { cellOverrides[id] = nil } else { cellOverrides[id] = decision }
    }

    /// Stores a manual whole-epoch choice, or removes it to resume automatic rules.
    func setEpochDecision(_ decision: PSAEpochDecision, epoch: Int) {
        if decision == .automatic { epochOverrides[epoch] = nil } else { epochOverrides[epoch] = decision }
    }

    /// A waveform label is an explicit edit, so it must supersede an earlier
    /// matrix decision just as editing that decision in the matrix would.
    /// Translates waveform quality labels into review decisions. Bad adds a labeled rejection;
    /// good trusts health and keeps the epoch; clearing the label removes its manual override.
    func applyWaveformQualityLabel(_ label: SegmentQualityLabel?, epoch: Int) {
        guard preparation.segments.indices.contains(epoch) else { return }
        suggestedRejectedEpochReasons[epoch]?.removeAll { $0 == "Labeled Bad" }
        if suggestedRejectedEpochReasons[epoch]?.isEmpty == true {
            suggestedRejectedEpochReasons[epoch] = nil
        }
        trustedEpochHealth.remove(epoch)
        switch label {
        case .bad:
            suggestEpochRejection(epoch, reason: "Labeled Bad")
            setEpochDecision(.reject, epoch: epoch)
        case .good:
            trustEpochHealth(epoch)
            setEpochDecision(.keep, epoch: epoch)
        case nil:
            setEpochDecision(.automatic, epoch: epoch)
        }
    }

    /// Adds an automatic rejection reason for one epoch; explicit manual decisions still win.
    func suggestEpochRejection(_ epoch: Int, reason: String) {
        suggestedRejectedEpochReasons[epoch, default: []].append(reason)
    }

    /// Applies a cell decision to the selected channels across every epoch.
    func setChannelDecision(_ decision: PSACellDecision, channels: Set<Int>) {
        for channel in channels {
            for epoch in preparation.segments.indices {
                setCellDecision(decision, for: .init(channelIndex: channel, epochIndex: epoch))
            }
        }
    }

    /// Applies the same whole-epoch decision to each selected original epoch index.
    func setEpochDecision(_ decision: PSAEpochDecision, epochs: Set<Int>) {
        for epoch in epochs { setEpochDecision(decision, epoch: epoch) }
    }

    /// Selects channels and clears cell/epoch selection so inspector modes remain exclusive.
    func selectChannels(_ channels: Set<Int>) {
        selectedChannels = channels
        selectedEpochs.removeAll()
        selectedCell = nil
    }

    /// Selects epochs and clears cell/channel selection so inspector modes remain exclusive.
    func selectEpochs(_ epochs: Set<Int>) {
        selectedEpochs = epochs
        selectedChannels.removeAll()
        selectedCell = nil
    }

    /// Selects a single cell and clears whole-channel/whole-epoch selections.
    func selectCell(_ cell: PSADecisionCellID) {
        selectedCell = cell
        selectedChannels.removeAll()
        selectedEpochs.removeAll()
    }

    private func rejectionLog() -> PSAExclusionSummary.MatrixRejectionLog {
        var log = PSAExclusionSummary.MatrixRejectionLog()
        for (index, segment) in preparation.segments.enumerated() {
            guard let explanation = rejectionExplanation(for: index) else { continue }
            for reason in rejectionReasons(for: index) { log.reasonCounts[reason, default: 0] += 1 }
            let flag = segment.sourceCode == segment.category ? "" : " (\(segment.sourceCode))"
            log.trials.append("Trial \(index + 1) · \(segment.category)\(flag) — \(explanation)")
        }
        return log
    }

    /// Copies decision inputs into a Sendable value for work outside MainActor.
    /// The worker uses this snapshot instead of reading changing UI state during processing.
    func snapshot() -> PSADecisionMatrixSnapshot {
        .init(
            preparation: preparation,
            channelPriorGoodnessScores: (0..<preparation.signal.numberOfChannels).map(displayedChannelGoodness),
            interpolationHealthThreshold: interpolationHealthThreshold,
            epochRejectionHealthThreshold: epochRejectionHealthThreshold,
            interpolationChannelLimit: interpolationChannelLimit,
            detectorSuggestions: automaticDetectorSuggestions,
            suggestedRejectedEpochs: Set(preparation.segments.indices.filter { !fixedRejectionReasons(for: $0).isEmpty }),
            trustedEpochHealth: trustedEpochHealth,
            cellOverrides: cellOverrides,
            epochOverrides: epochOverrides,
            rejectionLog: rejectionLog(),
            alreadyInterpolatedChannels: recordingInterpolatedChannels
        )
    }

    /// Rebuilding evidence (for example after changing reference) preserves
    /// explicit decisions by trial identity, never by the current sort order.
    /// Carries manual choices into rebuilt evidence by matching stable segment IDs.
    /// Old array positions cannot identify epochs after filtering/reordering. Invalid channel
    /// indices are skipped; custom amplitude settings and display sorts are also retained.
    func restoreManualDecisions(from previous: PSADecisionMatrixModel) {
        queueFilter = previous.queueFilter
        layout = previous.layout
        channelOrder = previous.channelOrder
        epochOrder = previous.epochOrder
        interpolationHealthThreshold = previous.interpolationHealthThreshold
        epochRejectionHealthThreshold = previous.epochRejectionHealthThreshold
        interpolationChannelLimit = min(preparation.signal.numberOfChannels, previous.interpolationChannelLimit)
        if previous.amplitudeRange != previous.preparation.amplitudeBounds {
            amplitudeRange = previous.amplitudeRange
        }
        let current = Dictionary(uniqueKeysWithValues: preparation.segments.enumerated().map { ($0.element.id, $0.offset) })
        for (oldEpoch, decision) in previous.epochOverrides {
            guard previous.preparation.segments.indices.contains(oldEpoch),
                  let epoch = current[previous.preparation.segments[oldEpoch].id] else { continue }
            epochOverrides[epoch] = decision
        }
        for (oldCell, decision) in previous.cellOverrides {
            guard previous.preparation.segments.indices.contains(oldCell.epochIndex),
                  oldCell.channelIndex < preparation.signal.numberOfChannels,
                  let epoch = current[previous.preparation.segments[oldCell.epochIndex].id] else { continue }
            cellOverrides[.init(channelIndex: oldCell.channelIndex, epochIndex: epoch)] = decision
        }
    }
}

nonisolated struct PSADecisionMatrixSnapshot: Sendable {
    var preparation: PSADecisionMatrixPreparation
    var channelPriorGoodnessScores: [Int]
    var interpolationHealthThreshold: Double
    var epochRejectionHealthThreshold: Double
    var interpolationChannelLimit: Int
    var detectorSuggestions: Set<PSADecisionCellID>
    var suggestedRejectedEpochs: Set<Int>
    var trustedEpochHealth: Set<Int>
    var cellOverrides: [PSADecisionCellID: PSACellDecision]
    var epochOverrides: [Int: PSAEpochDecision]
    var rejectionLog: PSAExclusionSummary.MatrixRejectionLog
    var alreadyInterpolatedChannels = Set<Int>()

    /// Snapshot equivalent of the UI’s 60/25/15 score, independent of actor-bound model state.
    private func integratedGoodness(channel: Int, epoch: Int) -> Int {
        let local = preparation.localFastGoodnessScores.indices.contains(epoch)
            && preparation.localFastGoodnessScores[epoch].indices.contains(channel)
            ? Double(preparation.localFastGoodnessScores[epoch][channel]) : 100
        let channelPrior = channelPriorGoodnessScores.indices.contains(channel)
            ? Double(channelPriorGoodnessScores[channel]) : 100
        let epochGoodness = preparation.epochGoodnessScores.indices.contains(epoch)
            ? Double(preparation.epochGoodnessScores[epoch]) : 100
        return Int((0.60 * local + 0.25 * channelPrior + 0.15 * epochGoodness).rounded())
    }

    /// Resolves a cell using only frozen inputs, with the same override priority as the UI.
    private func cellDecision(channel: Int, epoch: Int) -> PSACellDecision {
        let id = PSADecisionCellID(channelIndex: channel, epochIndex: epoch)
        if let explicit = cellOverrides[id], explicit != .automatic { return explicit }
        if alreadyInterpolatedChannels.contains(channel) { return .keep }
        return detectorSuggestions.contains(id)
            || Double(integratedGoodness(channel: channel, epoch: epoch)) < interpolationHealthThreshold
            ? .interpolate : .keep
    }

    /// Resolves an epoch using the snapshot’s explicit choices, rejection suggestions,
    /// interpolation feasibility, trusted health, and final health threshold.
    private func epochDecision(_ epoch: Int) -> PSAEpochDecision {
        if let explicit = epochOverrides[epoch], explicit != .automatic { return explicit }
        if suggestedRejectedEpochs.contains(epoch) { return .reject }
        let bad = Set((0..<preparation.signal.numberOfChannels).filter {
            cellDecision(channel: $0, epoch: epoch) == .interpolate
        })
        if psaInterpolationFeasibilityReason(
            bad: bad,
            channelCount: preparation.signal.numberOfChannels,
            positions: preparation.electrodePositions,
            globallyBad: preparation.globallyBadChannels,
            maximumInterpolatedChannels: interpolationChannelLimit,
            adjacencyRadius: preparation.spatialAdjacencyRadius
        ) != nil { return .reject }
        if trustedEpochHealth.contains(epoch) { return .keep }
        let goodness = preparation.epochGoodnessScores.indices.contains(epoch)
            ? preparation.epochGoodnessScores[epoch] : 100
        return Double(goodness) < epochRejectionHealthThreshold ? .reject : .keep
    }

    /// Builds a new signal containing kept epochs, interpolating selected cells before compaction.
    /// Reindexes sample bounds and stimulus events in the shorter signal; returns nil if empty.
    /// Reference/baseline changes used for review evidence are not applied here.
    func materializedResult(partialExclusions: [Int: Set<String>] = [:]) -> PSABuildResult? {
        let sourceSignal = preparation.sourceSignal
        // Swift arrays use value semantics: changing this working copy leaves the source
        // signal intact. The weight cache reuses interpolation geometry across epochs.
        var data = sourceSignal.data
        let cache = SphericalSplineWeightCache()
        for epoch in preparation.segments.indices where epochDecision(epoch) == .keep {
            let segment = preparation.segments[epoch]
            let bad = Set((0..<sourceSignal.numberOfChannels).filter {
                cellDecision(channel: $0, epoch: epoch) == .interpolate
            })
            EpochBadChannelDetector.interpolate(
                badChannels: bad,
                in: &data,
                range: segment.startSample..<(segment.endSample + 1),
                positions: preparation.electrodePositions,
                excludingGloballyBad: preparation.globallyBadChannels,
                weightCache: cache
            )
        }

        // After interpolation, append only kept epochs. outputStart is a coordinate in
        // the new concatenated signal, not the original recording.
        var compacted = Array(repeating: [Float](), count: sourceSignal.numberOfChannels)
        var keptSegments: [EpochSegment] = []
        var outputStart = 0
        for epoch in preparation.segments.indices where epochDecision(epoch) == .keep {
            let old = preparation.segments[epoch]
            let length = old.endSample - old.startSample + 1
            guard length > 0 else { continue }
            for channel in compacted.indices {
                guard data[channel].indices.contains(old.startSample), data[channel].indices.contains(old.endSample) else { continue }
                compacted[channel].append(contentsOf: data[channel][old.startSample...old.endSample])
            }
            let categories = old.averageCategories.filter { !(partialExclusions[epoch]?.contains($0) ?? false) }
            keptSegments.append(EpochSegment(
                startSample: outputStart,
                endSample: outputStart + length - 1,
                stimulusOffsetSamples: old.stimulusOffsetSamples,
                category: categories.first ?? old.category,
                sourceCode: old.sourceCode,
                sourceTimeSeconds: old.sourceTimeSeconds,
                colorIndex: old.colorIndex,
                contributingEpochCount: old.contributingEpochCount,
                subject: old.subject,
                additionalCategories: Array(categories.dropFirst())
            ))
            outputStart += length
        }
        guard !keptSegments.isEmpty, compacted.first?.isEmpty == false else { return nil }
        let events = keptSegments.enumerated().map { index, segment in
            let stimulusSample = segment.startSample + segment.stimulusOffsetSamples
            let stimulusTime = Double(stimulusSample) / sourceSignal.samplingRate
            return MFFEvent(
                id: "psa-reviewed-\(index)",
                code: segment.category,
                beginTimeSeconds: stimulusTime,
                rawBeginTime: String(format: "%.6f", stimulusTime),
                sourceFile: "PSA Decision Matrix"
            )
        }
        let signal = MFFSignalData(
            signalURL: sourceSignal.signalURL,
            signalType: sourceSignal.signalType,
            numberOfChannels: sourceSignal.numberOfChannels,
            samplingRate: sourceSignal.samplingRate,
            duration: Double(outputStart) / sourceSignal.samplingRate,
            recordingStartTime: sourceSignal.recordingStartTime,
            events: events,
            data: compacted,
            channelNames: sourceSignal.channelNames
        )
        return PSABuildResult(
            signal: signal,
            segments: keptSegments,
            message: "\(keptSegments.count) reviewed epochs"
        )
    }
}

private enum PSAMatrixDragMode {
    case channels(anchorRow: Int)
    case epochs(anchorColumn: Int)
    case cell
}

/// Native, noninteractive help keeps these summaries small and out of the
/// selection workflow. Hover state lives outside the matrix view so moving
/// between badges does not rebuild the canvas or change selection/decisions.
@MainActor
private struct PSAMatrixHealthHover: ViewModifier {
    var model: PSADecisionMatrixModel
    var layout: PSAMatrixHealthHoverLayout
    @State private var target: PSAMatrixHealthHoverTarget?

    /// Adds native help tracking without creating a separate view for every matrix cell.
    /// Only a changed hover target updates state; a changed layout clears stale help.
    func body(content: Content) -> some View {
        content
            .help(model.healthHoverSummary(for: target))
            .onContinuousHover { phase in
                let next: PSAMatrixHealthHoverTarget?
                switch phase {
                case .active(let point): next = layout.target(at: point)
                case .ended: next = nil
                }
                if next != target { target = next }
            }
            .onChange(of: layout) { _, _ in target = nil }
    }
}

enum PSATrialQueueFilter: String, CaseIterable {
    case all = "All"
    case rejected = "Rejected"
    case watch = "Watch"
    case good = "Good"
}

enum PSAReviewLayout: String, CaseIterable {
    case compact = "Compact"
    case rejectedQueue = "Trial queue"
}

private enum PSAMatrixViewMode: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case detail = "Detail"
    var id: String { rawValue }
}

private struct PSAOverviewBrush {
    var anchor: CGPoint
    var current: CGPoint

    /// Normalizes a drag into a rectangle regardless of which direction the pointer moved.
    var rect: CGRect {
        CGRect(
            x: min(anchor.x, current.x),
            y: min(anchor.y, current.y),
            width: abs(current.x - anchor.x),
            height: abs(current.y - anchor.y)
        )
    }
}

private struct PSAOverviewSelection {
    var channels: [Int]
    var epochs: [Int]
    // Relative to the grid body so opening/resizing the inspector preserves the highlight.
    var normalizedRect: CGRect
}

private enum PSAOverviewDragMode {
    case area
    case channels(anchorRow: Int)
    case epochs(anchorColumn: Int)
}

/// Renders the review model and routes user decisions back to it. Geometry uses
/// view coordinates in points; channels/epochs are indices into the underlying data.
/// Keep that conversion explicit when following drawing, hit-testing and scrolling.
struct PSADecisionMatrixView: View {
    @Bindable var model: PSADecisionMatrixModel
    var isApplying: Bool
    var isRunningFullChannelHealth: Bool
    var allowsFullHealthUpgrade: Bool
    var fallbackMessage: String
    var progress: Double?
    var progressMessage: String?
    var onBack: () -> Void
    var onCancel: () -> Void
    var onRunFullChannelHealth: () -> Void
    var onAverage: () -> Void
    var onNavigate: (_ channel: Int?, _ epoch: Int?) -> Void = { _, _ in }
    var isFloating = true
    @State private var dragMode: PSAMatrixDragMode?
    @State private var showsScoringInfo = false
    @State private var showsThresholds = false
    @State private var showsLegend = false
    @State private var showsMoreDetails = false
    @State private var summaryFitsInToolbar = false
    @State private var showsSelectionDetails = false
    @State private var showsArtifactDetails = false
    @State private var matrixScrollOffset = CGPoint.zero
    @State private var matrixViewMode: PSAMatrixViewMode = .overview
    @State private var overviewBrush: PSAOverviewBrush?
    @State private var overviewSelection: PSAOverviewSelection?
    @State private var overviewDragMode: PSAOverviewDragMode?
    @State private var detailChannels: Set<Int>?
    @State private var detailEpochs: Set<Int>?

    private var cellWidth: CGFloat { model.detailColumnWidth }
    private let rowHeight: CGFloat = 24
    private let leftWidth: CGFloat = 164
    private let headerHeight: CGFloat = 76

    /// Composes controls, the matrix, optional selection details, and commit/cancel controls.
    /// Bindings connect controls to the observable model; local State owns transient UI choices.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            stepHeader
            controls
            if !summaryFitsInToolbar {
                VStack(alignment: .leading, spacing: 2) {
                    categorySummary
                    rejectionSummary
                }
            }
            if model.layout == .compact {
                matrix.frame(minHeight: 100)
                if showsSelectionDetails && hasInspectionSelection {
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        selectionDetailsPane
                        if overviewSelection == nil, let epoch = model.inspectedEpoch {
                            PSAReviewButterfly(model: model, epoch: epoch, onNavigate: onNavigate)
                        }
                    }
                    .frame(height: isFloating ? 152 : 200)
                } else {
                    selectionSummary
                }
            } else {
                Divider()
                PSARejectedTrialQueue(model: model) { channel, epoch in
                    clearOverviewSelection()
                    onNavigate(channel, epoch)
                }
                .frame(maxHeight: .infinity)
            }
            footer
        }
        .padding(isFloating ? 12 : 20)
        .frame(
            minWidth: isFloating ? 760 : 1120,
            idealWidth: isFloating ? 900 : 1320,
            minHeight: isFloating ? 440 : 680,
            idealHeight: isFloating ? 535 : 820
        )
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.size.width >= 1180
        } action: { fits in
            summaryFitsInToolbar = fits
        }
        .disabled(isApplying)
        .onAppear {
            if !hasInspectionSelection, let epoch = model.orderedEpochs.first {
                model.selectEpochs([epoch])
            }
            showsSelectionDetails = hasInspectionSelection
        }
        .onChange(of: model.selectedCell) { _, cell in
            // Also follow selections made in the epoched waveform, without rescanning evidence.
            if cell != nil, dragMode == nil, overviewDragMode == nil {
                clearOverviewSelection()
                showsSelectionDetails = true
            }
        }
    }

    /// Whether any cell, row, column, or overview rectangle can populate the inspector.
    private var hasInspectionSelection: Bool {
        overviewSelection != nil || model.selectedCell != nil
            || !model.selectedChannels.isEmpty || !model.selectedEpochs.isEmpty
    }

    /// Scrolls inspection content independently of the matrix and resets it for a new cell.
    private var selectionDetailsPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selectionDetailsTitle).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer()
                Button { showsSelectionDetails = false } label: {
                    Image(systemName: "sidebar.right")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Details")
                .help("Hide selection details")
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if overviewSelection == nil, let epoch = model.inspectedEpoch {
                        PSAReviewEpochSummary(model: model, epoch: epoch)

                    } else {
                        inspector
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            }
            // A new cell starts at its exclusion explanation, not at the
            // previous cell's scrolled-down evidence. The matrix stays put.
            .id(model.selectedCell)
        }
        .padding(.leading, 10)
        .frame(minWidth: 230, idealWidth: 260, maxWidth: 300, maxHeight: .infinity)
    }

    /// Chooses a title matching the active area, channel, epoch, or cell selection.
    private var selectionDetailsTitle: String {
        if overviewSelection == nil, let cell = model.selectedCell {
            return "\(channelName(cell.channelIndex)) · Epoch \(cell.epochIndex + 1)"
        }
        return "Selection details"
    }

    /// Explains the three inputs to the integrated cell score beside the review controls.
    private var cellScoreExplanation: String {
        switch model.channelPriorKind {
        case .fullRecording:
            return "Cell score: 60% channel-in-epoch evidence · 25% full Channel Health · 15% Segment Health"
        case .fastRecording:
            return "Cell score: 60% channel-in-epoch evidence · 25% fast recording health · 15% Segment Health"
        case .segmentMedian:
            return "Cell score: 60% channel-in-epoch evidence · 25% median epoch-set channel health · 15% Segment Health"
        }
    }

    /// Displays review-step context and the count of epochs that can currently be averaged.
    private var stepHeader: some View {
        HStack(spacing: 8) {
            if isFloating {
                Text("Review epochs").font(.headline)
            } else {
                Label("Configure", systemImage: "1.circle.fill").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                Label("Review decisions", systemImage: "2.circle.fill").fontWeight(.semibold)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                Label("Average", systemImage: "3.circle").foregroundStyle(.secondary)
            }
            Button { showsScoringInfo.toggle() } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.plain)
            .help("Scoring and channel health")
            .popover(isPresented: $showsScoringInfo) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(cellScoreExplanation)
                    if !model.hasRecordingWideChannelHealth {
                        Text(fallbackMessage).foregroundStyle(.secondary)
                        if allowsFullHealthUpgrade {
                            Button("Run Full Channel Health", action: onRunFullChannelHealth)
                                .disabled(isRunningFullChannelHealth || isApplying)
                        }
                    }
                    Text("Blue cells are planned interpolation. Rejected trials remain visible and are excluded when averaging.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption).padding(14).frame(width: 330)
            }
            Button("Legend…") { showsLegend.toggle() }
                .popover(isPresented: $showsLegend) { matrixLegend }
            Button("More details…") { showsMoreDetails.toggle() }
                .disabled(!hasInspectionSelection)
                .popover(isPresented: $showsMoreDetails) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(selectionDetailsTitle).font(.headline)
                        Divider()
                        if overviewSelection == nil, let cell = model.selectedCell {
                            cellHealthAndMeasurements(cell)
                            Divider()
                        }
                        ScrollView { inspector.frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .padding(16).frame(width: 550, height: 390)
                    .controlSize(.regular)
                }
            if summaryFitsInToolbar { categorySummary } else { Spacer() }
            Text("\(model.keptEpochCount) kept · \(model.rejectedEpochCount) rejected")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    /// Builds sort, display-mode, and decision-threshold controls. Slider Bindings adapt
    /// numeric UI values to the model’s decision settings, whose observers invalidate caches.
    private var controls: some View {
        HStack(spacing: 8) {
            Picker("Layout", selection: $model.layout) {
                ForEach(PSAReviewLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            Picker("Channels", selection: $model.channelOrder) {
                ForEach(PSAChannelMatrixOrder.allCases) { Text($0.rawValue).tag($0) }
            }.frame(width: 160)
            Picker("Epochs", selection: $model.epochOrder) {
                ForEach(PSAEpochMatrixOrder.allCases) { Text($0.rawValue).tag($0) }
            }.frame(width: 155)
            .help("Epoch goodness sorts by Segment Health. Rejected first groups all excluded epochs first, then sorts each group by goodness, lowest first.")
            if summaryFitsInToolbar { rejectionSummary } else { Spacer(minLength: 0) }
            if model.layout == .compact {
                Button {
                    if matrixViewMode == .overview { matrixViewMode = .detail } else { fitAllOverview() }
                } label: {
                    Image(systemName: matrixViewMode == .overview ? "plus.magnifyingglass" : "minus.magnifyingglass")
                }
                .help(matrixViewMode == .overview ? "Detail matrix" : "Overview matrix")
                .accessibilityLabel(matrixViewMode == .overview ? "Detail matrix" : "Overview matrix")
            }
            Button("Thresholds…") { showsThresholds.toggle() }
                .popover(isPresented: $showsThresholds) { thresholds.padding(16).frame(width: 330) }
        }
        .controlSize(.small)
        .font(.caption)
    }

    private var thresholds: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Interpolate channels below", systemImage: "point.3.connected.trianglepath.dotted")
                HStack {
                    Slider(value: $model.interpolationHealthThreshold, in: 0...100, step: 1)
                    Text("\(Int(model.interpolationHealthThreshold))%").monospacedDigit().frame(width: 36)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Label("Reject epochs below", systemImage: "xmark.rectangle")
                HStack {
                    Slider(value: $model.epochRejectionHealthThreshold, in: 0...100, step: 1)
                    Text("\(Int(model.epochRejectionHealthThreshold))%").monospacedDigit().frame(width: 36)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Label("Max interpolated / epoch", systemImage: "number")
                HStack {
                    Slider(value: Binding(
                        get: { Double(model.interpolationChannelLimit) },
                        set: { model.interpolationChannelLimit = Int($0.rounded()) }
                    ), in: 0...Double(max(model.preparation.signal.numberOfChannels, 1)), step: 1)
                    Text("\(model.interpolationChannelLimit)").monospacedDigit().frame(width: 36)
                }
            }
            .help("Maximum channels to interpolate within each epoch. Raising this does not bypass artifact rules, epoch health, electrode positions, or spatial safety checks.")
            Divider()
            amplitudeControls
        }
        .font(.caption)
    }

    /// Edits lower/upper amplitude cutoffs while preserving an ordered closed range.
    private var amplitudeControls: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Amplitude (µV)", systemImage: "waveform.path")
            PSAAmplitudeRangeSlider(
                range: $model.amplitudeRange,
                bounds: amplitudeSliderBounds
            )
            HStack(spacing: 4) {
                TextField("Min", value: Binding(
                    get: { model.amplitudeRange.lowerBound },
                    set: { value in
                        if value.isFinite {
                            model.amplitudeRange = min(value, model.amplitudeRange.upperBound)...model.amplitudeRange.upperBound
                        }
                    }
                ), format: .number.precision(.fractionLength(0...1)))
                .frame(width: 50)
                .accessibilityLabel("Minimum amplitude in microvolts")
                Text("to").foregroundStyle(.secondary)
                TextField("Max", value: Binding(
                    get: { model.amplitudeRange.upperBound },
                    set: { value in
                        if value.isFinite {
                            model.amplitudeRange = model.amplitudeRange.lowerBound...max(value, model.amplitudeRange.lowerBound)
                        }
                    }
                ), format: .number.precision(.fractionLength(0...1)))
                .frame(width: 50)
                .accessibilityLabel("Maximum amplitude in microvolts")
            }
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
        }
        .frame(minWidth: 125, maxWidth: .infinity)
        .help("Minimum and maximum amplitude allowed in raw and reviewed epoch evidence. Drag either thumb or type exact µV values. Automatic decisions and averaging update together; manual choices, health, slope/acceleration and artifact rules remain in force. These review cutoffs do not change the configuration sheet's processing settings.")
    }

    /// Keeps the amplitude slider wide enough for defaults, original bounds, and current bounds.
    private var amplitudeSliderBounds: ClosedRange<Double> {
        let lower = min(-500, model.preparation.amplitudeBounds.lowerBound, model.amplitudeRange.lowerBound)
        let upper = max(500, model.preparation.amplitudeBounds.upperBound, model.amplitudeRange.upperBound)
        return lower...upper
    }

    /// Shows kept/total epoch counts by category using current resolved decisions.
    private var categorySummary: some View {
        HStack(spacing: 10) {
            Text("Kept by category")
                .font(.caption.weight(.semibold))
                .fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.categorySummaries) { summary in
                        HStack(spacing: 5) {
                            Text(summary.category.isEmpty ? "Uncategorized" : summary.category)
                                .font(.caption).lineLimit(1)
                            Text("\(summary.kept)/\(summary.total)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(psaHealthColor(summary.total > 0 ? 100 * summary.kept / summary.total : 0).opacity(0.16), in: Capsule())
                        .help("\(summary.kept) of \(summary.total) epochs kept · Event flags: \(summary.sourceCodes.joined(separator: ", "))")
                    }
                }
            }
        }
    }

    /// Summarizes overlapping whole-epoch rejection reasons without treating counts as disjoint.
    private var rejectionSummary: some View {
        HStack(spacing: 8) {
            Text("Rejected because")
                .font(.caption.weight(.semibold))
                .fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    if model.rejectedEpochCount == 0 { Text("None").font(.caption).foregroundStyle(.secondary) }
                    ForEach(model.rejectionReasonSummaries) { summary in
                        Text("\(summary.reason) \(summary.count)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.red.opacity(0.14), in: Capsule())
                    }
                }
            }
            Text("Counts can overlap")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
        .help("One epoch can have more than one rejection reason, so reason counts need not add up to the rejected total.")
    }

    /// Explains health colors, interpolation, exclusions, and manual override markings.
    private var matrixLegend: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.layout == .rejectedQueue {
                Text("Trial voltage matrix").font(.headline)
                Text("Each cell shows the signed source peak with the largest absolute voltage. Blue is negative, white is zero, and red is positive. Gray marks missing evidence. Crosses mark rejected trials.")
                Divider()
            }
            Text(model.layout == .compact ? "Matrix legend" : "Health and decisions").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2),
                      alignment: .leading, spacing: 9) {
                legendSwatch("Healthy · 75–100%", color: .green)
                legendSwatch("Review · 45–74%", color: .yellow)
                legendSwatch("Poor · 0–44%", color: .red)
                legendSwatch("Interpolated", color: .blue)
                legendSymbol("Corrected artifact", systemName: "checkmark.circle.fill", color: .purple)
                legendSymbol("Uncorrected artifact", systemName: "exclamationmark.circle.fill", color: .orange)
                legendSymbol("Correction disabled", systemName: "slash.circle.fill", color: .gray)
                legendSymbol("Excluded epoch", systemName: "xmark.rectangle.fill", color: .red)
                legendSymbol("Manual decision", systemName: "square", color: .primary)
            }
            Divider()
            Text("Epoch symbols").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2),
                      alignment: .leading, spacing: 9) {
                ForEach(PSAEpochStatusIcon.allCases, id: \.rawValue) { icon in
                    legendSymbol(icon.title, systemName: icon.rawValue, color: .secondary)
                        .help(icon.explanation)
                }
            }
            Text("Butterfly traces use the same health ranges. Red shading marks artifact intervals.")
                .foregroundStyle(.secondary)
        }
        .font(.callout).padding(16).frame(width: 410)
        .accessibilityElement(children: .contain)
    }

    /// Reusable color swatch and caption for the matrix legend.
    private func legendSwatch(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color.opacity(0.9))
                .frame(width: 11, height: 11)
            Text(label).fixedSize()
        }
    }

    /// Reusable symbol and caption for non-color legend entries.
    private func legendSymbol(_ label: String, systemName: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemName)
                .foregroundStyle(color)
            Text(label).fixedSize()
        }
    }

    /// Chooses the fit-all overview or the scrollable, fixed-size detail matrix.
    private var matrix: some View {
        Group {
            switch matrixViewMode {
            case .overview:
                overviewMatrix
            case .detail:
                detailMatrix
            }
        }
    }

    /// Sorted channel indices restricted to the optional zoomed overview selection.
    private var displayedDetailChannels: [Int] {
        guard let detailChannels else { return model.orderedChannels }
        return model.orderedChannels.filter(detailChannels.contains)
    }

    /// Sorted epoch indices restricted to the optional zoomed overview selection.
    private var displayedDetailEpochs: [Int] {
        guard let detailEpochs else { return model.orderedEpochs }
        return model.orderedEpochs.filter(detailEpochs.contains)
    }

    /// Builds a scrollable Canvas with fixed-size cells and pinned identity rails.
    /// Synchronous drawing keeps the rails aligned with scrolling; one gesture handles
    /// selection instead of allocating a SwiftUI view for every channel/epoch pair.
    private var detailMatrix: some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                // Keep this canvas synchronous. Its pinned labels are cheap to
                // draw, and letting an asynchronous frame arrive after the
                // scroll offset changed made the epoch/channel rails visibly
                // lag behind the cells (and occasionally disappear).
                Canvas(opaque: true, rendersAsynchronously: false) { context, _ in
                    drawDetailMatrix(
                        context: &context,
                        channels: displayedDetailChannels,
                        epochs: displayedDetailEpochs,
                        viewportSize: geometry.size
                    )
                }
                    .modifier(PSAMatrixHealthHover(model: model, layout: .init(
                        channels: displayedDetailChannels, epochs: displayedDetailEpochs,
                        gridOrigin: CGPoint(x: leftWidth, y: headerHeight),
                        cellSize: CGSize(width: cellWidth, height: rowHeight),
                        channelHealthBounds: CGRect(
                            x: max(matrixScrollOffset.x, 0) + 104,
                            y: max(matrixScrollOffset.y, 0) + headerHeight,
                            width: 42, height: max(geometry.size.height - headerHeight, 0)
                        ),
                        epochHealthBounds: CGRect(
                            x: max(matrixScrollOffset.x, 0) + leftWidth,
                            y: max(matrixScrollOffset.y, 0),
                            width: max(geometry.size.width - leftWidth, 0), height: headerHeight
                        )
                    )))
                    .frame(
                        width: leftWidth + CGFloat(displayedDetailEpochs.count) * cellWidth,
                        height: headerHeight + CGFloat(displayedDetailChannels.count) * rowHeight
                    )
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged(handleMatrixDrag)
                            .onEnded { _ in
                                if let cell = model.selectedCell {
                                    onNavigate(cell.channelIndex, cell.epochIndex)
                                } else if model.selectedChannels.count == 1 {
                                    onNavigate(model.selectedChannels.first, nil)
                                } else if model.selectedEpochs.count == 1 {
                                    onNavigate(nil, model.selectedEpochs.first)
                                }
                                dragMode = nil
                                clearOverviewSelection()
                                showsSelectionDetails = true
                            }
                    )
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            fitAllOverview()
                        }
                    )
            }
            .onScrollGeometryChange(for: CGPoint.self) { geometry in
                geometry.contentOffset
            } action: { _, offset in
                matrixScrollOffset = offset
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .help("Double-click the detail background to return to Fit All.")
        }
    }

    /// Returns to the fit-all overview, clearing detail filters and its scroll position.
    private func fitAllOverview() {
        detailChannels = nil
        detailEpochs = nil
        matrixScrollOffset = .zero
        matrixViewMode = .overview
    }

    private let overviewLeftWidth: CGFloat = 74
    private let overviewHeaderHeight: CGFloat = 42

    /// Whether the current overview gesture is selecting a rectangular area.
    private var isOverviewAreaDrag: Bool {
        guard let overviewDragMode else { return false }
        if case .area = overviewDragMode { return true }
        return false
    }

    /// Fits all channels and epochs into the available canvas. Noninteractive overlays
    /// show the drag brush/selected rectangle without intercepting the selection gesture.
    private var overviewMatrix: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                Canvas(opaque: true, rendersAsynchronously: true) { context, _ in
                    drawOverviewMatrix(context: &context, size: size)
                }
                .modifier(PSAMatrixHealthHover(model: model, layout: .init(
                    channels: model.orderedChannels, epochs: model.orderedEpochs,
                    gridOrigin: CGPoint(x: overviewLeftWidth, y: overviewHeaderHeight),
                    cellSize: CGSize(
                        width: max(size.width - overviewLeftWidth, 0) / CGFloat(max(model.orderedEpochs.count, 1)),
                        height: max(size.height - overviewHeaderHeight, 0) / CGFloat(max(model.orderedChannels.count, 1))
                    ),
                    channelHealthBounds: CGRect(
                        x: overviewLeftWidth - 13, y: overviewHeaderHeight,
                        width: 11, height: max(size.height - overviewHeaderHeight, 0)
                    ),
                    epochHealthBounds: CGRect(
                        x: overviewLeftWidth, y: 0,
                        width: max(size.width - overviewLeftWidth, 0), height: overviewHeaderHeight
                    )
                )))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { handleOverviewDrag($0, size: size) }
                        .onEnded { finishOverviewDrag($0, size: size) }
                )

                if let brush = overviewBrush, isOverviewAreaDrag {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.13))
                        .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 2))
                        .frame(width: brush.rect.width, height: brush.rect.height)
                        .offset(x: brush.rect.minX, y: brush.rect.minY)
                        .allowsHitTesting(false)
                } else if let selection = overviewSelection {
                    let rect = overviewSelectionRect(selection, size: size)
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.08))
                        .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 2))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                }

                VStack {
                    Spacer()
                    Text("\(model.orderedChannels.count) channels × \(model.orderedEpochs.count) epochs · click to inspect · drag to select")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                        .padding(8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onChange(of: model.channelOrder) { _, _ in clearOverviewSelection() }
            .onChange(of: model.epochOrder) { _, _ in clearOverviewSelection() }
        }
    }

    /// Clears the overview rectangle and in-progress brush, leaving model decisions intact.
    private func clearOverviewSelection() {
        overviewBrush = nil
        overviewSelection = nil
    }

    /// Converts stored fractional selection bounds back to pixels after a viewport resize.
    private func overviewSelectionRect(_ selection: PSAOverviewSelection, size: CGSize) -> CGRect {
        let width = max(size.width - overviewLeftWidth, 1)
        let height = max(size.height - overviewHeaderHeight, 1)
        return CGRect(
            x: overviewLeftWidth + selection.normalizedRect.minX * width,
            y: overviewHeaderHeight + selection.normalizedRect.minY * height,
            width: selection.normalizedRect.width * width,
            height: selection.normalizedRect.height * height
        )
    }

    /// Offers zoom and batch decisions for the selected rectangle. Cell actions affect
    /// its channel×epoch pairs; whole-epoch actions affect entire trials.
    @ViewBuilder
    private var overviewActions: some View {
        if let selection = overviewSelection {
            VStack(alignment: .leading, spacing: 12) {
                Text("Selected area").font(.headline)
                Text("\(selection.channels.count) channel\(selection.channels.count == 1 ? "" : "s") × \(selection.epochs.count) epoch\(selection.epochs.count == 1 ? "" : "s")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                selectedEpochRejectionSummary(Set(selection.epochs))
                artifactCorrectionInfo(epochs: Set(selection.epochs))
                Button("Zoom to Selection") {
                    detailChannels = Set(selection.channels)
                    detailEpochs = Set(selection.epochs)
                    matrixViewMode = .detail
                }
                .buttonStyle(.borderedProminent)
                Button("Interpolate Selected Cells") {
                    for channel in selection.channels {
                        for epoch in selection.epochs {
                            model.setCellDecision(
                                .interpolate,
                                for: .init(channelIndex: channel, epochIndex: epoch)
                            )
                        }
                    }
                }
                Button("Keep Selected Cells") {
                    for channel in selection.channels {
                        for epoch in selection.epochs {
                            model.setCellDecision(.keep, for: .init(channelIndex: channel, epochIndex: epoch))
                        }
                    }
                }
                Button("Return Selected Cells to Automatic") {
                    for channel in selection.channels {
                        for epoch in selection.epochs {
                            model.setCellDecision(.automatic, for: .init(channelIndex: channel, epochIndex: epoch))
                        }
                    }
                }
                Text("Cell decisions affect only this rectangle. Keeping cells does not override an epoch exclusion.")
                    .font(.caption2).foregroundStyle(.secondary)
                Divider()
                Button("Reject Selected Epochs") {
                    model.setEpochDecision(.reject, epochs: Set(selection.epochs))
                }
                Button("Keep Selected Epochs") {
                    model.setEpochDecision(.keep, epochs: Set(selection.epochs))
                }
                Button("Return Selected Epochs to Automatic") {
                    model.setEpochDecision(.automatic, epochs: Set(selection.epochs))
                }
                Text("Epoch decisions apply to the whole trial, across all channels.")
                    .font(.caption2).foregroundStyle(.secondary)
                Button("Clear Area") {
                    overviewSelection = nil
                    showsSelectionDetails = false
                }
                Text("Use the left or top margin to select entire channels or epochs.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Draws a dense overview using one path per color/status rather than one view per cell.
    /// Health rails remain visible even when the full grid compresses cells below a point.
    private func drawOverviewMatrix(context: inout GraphicsContext, size: CGSize) {
        let channels = model.orderedChannels
        let epochs = model.orderedEpochs
        guard !channels.isEmpty, !epochs.isEmpty,
              size.width > overviewLeftWidth, size.height > overviewHeaderHeight else { return }
        let matrixWidth = size.width - overviewLeftWidth
        let matrixHeight = size.height - overviewHeaderHeight
        let cellWidth = matrixWidth / CGFloat(epochs.count)
        let rowHeight = matrixHeight / CGFloat(channels.count)
        let epochDecisions = epochs.map(model.resolvedEpochDecision)
        let background = Color(nsColor: .controlBackgroundColor)
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))

        var greenCells = Path()
        var yellowCells = Path()
        var redCells = Path()
        var interpolatedCells = Path()
        var rejectedEpochs = Path()
        var overrides = Path()
        var interpolatedCounts = [Int](repeating: 0, count: channels.count)
        for (row, channel) in channels.enumerated() {
            let y = overviewHeaderHeight + CGFloat(row) * rowHeight
            for (column, epoch) in epochs.enumerated() {
                let x = overviewLeftWidth + CGFloat(column) * cellWidth
                let rect = CGRect(
                    x: x, y: y,
                    width: max(cellWidth + 0.2, 0.7),
                    height: max(rowHeight + 0.2, 0.7)
                )
                let id = PSADecisionCellID(channelIndex: channel, epochIndex: epoch)
                if model.recordingInterpolatedChannels.contains(channel) || model.resolvedCellDecision(id) == .interpolate {
                    interpolatedCells.addRect(rect)
                    interpolatedCounts[row] += 1
                } else {
                    switch model.integratedGoodness(channel: channel, epoch: epoch) {
                    case 75...: greenCells.addRect(rect)
                    case 45..<75: yellowCells.addRect(rect)
                    default: redCells.addRect(rect)
                    }
                }
                if model.cellOverrides[id] != nil { overrides.addRect(rect) }
            }
        }
        context.fill(greenCells, with: .color(.green.opacity(0.86)))
        context.fill(yellowCells, with: .color(.yellow.opacity(0.88)))
        context.fill(redCells, with: .color(.red.opacity(0.88)))
        context.fill(interpolatedCells, with: .color(.blue.opacity(0.9)))
        for (column, decision) in epochDecisions.enumerated() where decision == .reject {
            let x = overviewLeftWidth + CGFloat(column) * cellWidth
            rejectedEpochs.addRect(CGRect(
                x: x, y: overviewHeaderHeight,
                width: max(cellWidth, 0.7), height: matrixHeight
            ))
        }
        context.fill(rejectedEpochs, with: .color(.black.opacity(0.18)))
        // Purple is reserved for an artifact correction that was actually
        // applied. Manual decisions use the neutral foreground treatment that
        // the detail view already uses for override outlines.
        context.fill(overrides, with: .color(.primary.opacity(0.28)))

        // Marginal health strips make sorted rows and columns legible even
        // when individual overview cells are smaller than a point.
        for (row, channel) in channels.enumerated() {
            let y = overviewHeaderHeight + CGFloat(row) * rowHeight
            let color: Color = interpolatedCounts[row] == epochs.count
                ? .blue : psaHealthColor(model.displayedChannelGoodness(channel))
            context.fill(
                Path(CGRect(x: overviewLeftWidth - 13, y: y, width: 11, height: max(rowHeight, 0.7))),
                with: .color(color)
            )
        }
        for (column, epoch) in epochs.enumerated() {
            let x = overviewLeftWidth + CGFloat(column) * cellWidth
            context.fill(
                Path(CGRect(x: x, y: overviewHeaderHeight - 13, width: max(cellWidth, 0.7), height: 11)),
                with: .color(epochDecisions[column] == .reject ? .red : psaHealthColor(model.epochGoodness(epoch)))
            )
        }

        if let selected = model.selectedCell,
           let row = channels.firstIndex(of: selected.channelIndex),
           let column = epochs.firstIndex(of: selected.epochIndex) {
            let x = overviewLeftWidth + CGFloat(column) * cellWidth
            let y = overviewHeaderHeight + CGFloat(row) * rowHeight
            var focus = Path()
            focus.addRect(CGRect(x: x, y: overviewHeaderHeight, width: max(cellWidth, 1), height: matrixHeight))
            focus.addRect(CGRect(x: overviewLeftWidth, y: y, width: matrixWidth, height: max(rowHeight, 1)))
            context.stroke(focus, with: .color(.primary.opacity(0.75)), lineWidth: 1)
        }

        context.draw(
            Text(model.channelHealthScopeLabel).font(.system(size: 9, weight: .semibold)),
            at: CGPoint(x: (overviewLeftWidth - 13) / 2, y: 11),
            anchor: .center
        )
        context.draw(
            Text("Epoch health").font(.system(size: 9, weight: .semibold)),
            at: CGPoint(x: overviewLeftWidth + matrixWidth / 2, y: 11),
            anchor: .center
        )
        drawOverviewTicks(
            context: &context,
            channels: channels,
            epochs: epochs,
            cellWidth: cellWidth,
            rowHeight: rowHeight
        )
    }

    /// Draws sparse channel/epoch labels, increasing the stride when cells are too small
    /// for every label. Displayed epoch numbers are one-based; stored indices remain zero-based.
    private func drawOverviewTicks(
        context: inout GraphicsContext,
        channels: [Int],
        epochs: [Int],
        cellWidth: CGFloat,
        rowHeight: CGFloat
    ) {
        // Choose roughly one label per 16 vertical points and 28 horizontal points.
        // The small positive denominator prevents division by zero at extreme sizes.
        let channelStep = max(1, Int(ceil(16 / max(rowHeight, 0.1))))
        for row in stride(from: 0, to: channels.count, by: channelStep) {
            let channel = channels[row]
            context.draw(
                Text(channelName(channel)).font(.system(size: 8, design: .monospaced)).foregroundColor(.secondary),
                at: CGPoint(
                    x: overviewLeftWidth - 17,
                    y: overviewHeaderHeight + (CGFloat(row) + 0.5) * rowHeight
                ),
                anchor: .trailing
            )
        }
        let epochStep = max(1, Int(ceil(28 / max(cellWidth, 0.1))))
        for column in stride(from: 0, to: epochs.count, by: epochStep) {
            let epoch = epochs[column]
            context.draw(
                Text("\(epoch + 1)").font(.system(size: 8, design: .monospaced)).foregroundColor(.secondary),
                at: CGPoint(
                    x: overviewLeftWidth + (CGFloat(column) + 0.5) * cellWidth,
                    y: overviewHeaderHeight - 17
                ),
                anchor: .center
            )
        }
    }

    /// Chooses row, column, or rectangular selection from where the gesture began.
    /// The chosen mode persists for the drag; pointer coordinates are clamped to grid bounds.
    private func handleOverviewDrag(_ value: DragGesture.Value, size: CGSize) {
        let channels = model.orderedChannels
        let epochs = model.orderedEpochs
        guard !channels.isEmpty, !epochs.isEmpty else { return }
        let matrixWidth = max(size.width - overviewLeftWidth, 1)
        let matrixHeight = max(size.height - overviewHeaderHeight, 1)
        let rowHeight = matrixHeight / CGFloat(channels.count)
        let cellWidth = matrixWidth / CGFloat(epochs.count)
        if overviewDragMode == nil {
            if value.startLocation.x < overviewLeftWidth,
               value.startLocation.y >= overviewHeaderHeight {
                let row = overviewRow(at: value.startLocation.y, rowHeight: rowHeight, count: channels.count)
                overviewDragMode = .channels(anchorRow: row)
            } else if value.startLocation.y < overviewHeaderHeight,
                      value.startLocation.x >= overviewLeftWidth {
                let column = overviewColumn(at: value.startLocation.x, cellWidth: cellWidth, count: epochs.count)
                overviewDragMode = .epochs(anchorColumn: column)
            } else if value.startLocation.x >= overviewLeftWidth,
                      value.startLocation.y >= overviewHeaderHeight {
                overviewDragMode = .area
                overviewSelection = nil
                overviewBrush = .init(anchor: value.startLocation, current: value.location)
            }
        }
        switch overviewDragMode {
        case .area:
            overviewBrush?.current = CGPoint(
                x: min(max(value.location.x, overviewLeftWidth), size.width),
                y: min(max(value.location.y, overviewHeaderHeight), size.height)
            )
        case .channels(let anchor):
            let current = overviewRow(at: value.location.y, rowHeight: rowHeight, count: channels.count)
            model.selectChannels(Set(channels[min(anchor, current)...max(anchor, current)]))
        case .epochs(let anchor):
            let current = overviewColumn(at: value.location.x, cellWidth: cellWidth, count: epochs.count)
            model.selectEpochs(Set(epochs[min(anchor, current)...max(anchor, current)]))
        case nil:
            break
        }
    }

    /// Commits a finished overview gesture. A tiny area drag acts as a cell click; a larger
    /// one records channel/epoch indices plus normalized bounds for resizing and batch actions.
    /// The defer statement resets the gesture mode even on an early return.
    private func finishOverviewDrag(_ value: DragGesture.Value, size: CGSize) {
        defer { overviewDragMode = nil }
        switch overviewDragMode {
        case .area:
            guard let brush = overviewBrush else { return }
            let channels = model.orderedChannels
            let epochs = model.orderedEpochs
            let matrixWidth = max(size.width - overviewLeftWidth, 1)
            let matrixHeight = max(size.height - overviewHeaderHeight, 1)
            let rowHeight = matrixHeight / CGFloat(max(channels.count, 1))
            let cellWidth = matrixWidth / CGFloat(max(epochs.count, 1))
            if hypot(value.translation.width, value.translation.height) < 4 {
                let row = overviewRow(at: value.startLocation.y, rowHeight: rowHeight, count: channels.count)
                let column = overviewColumn(at: value.startLocation.x, cellWidth: cellWidth, count: epochs.count)
                let cell = PSADecisionCellID(channelIndex: channels[row], epochIndex: epochs[column])
                model.selectCell(cell)
                showsSelectionDetails = true
                onNavigate(cell.channelIndex, cell.epochIndex)
                overviewBrush = nil
                return
            }
            let rect = brush.rect.intersection(CGRect(
                x: overviewLeftWidth,
                y: overviewHeaderHeight,
                width: matrixWidth,
                height: matrixHeight
            ))
            guard rect.width > 1, rect.height > 1 else {
                overviewBrush = nil
                return
            }
            let firstRow = overviewRow(at: rect.minY, rowHeight: rowHeight, count: channels.count)
            let lastRow = overviewRow(at: rect.maxY, rowHeight: rowHeight, count: channels.count)
            let firstColumn = overviewColumn(at: rect.minX, cellWidth: cellWidth, count: epochs.count)
            let lastColumn = overviewColumn(at: rect.maxX, cellWidth: cellWidth, count: epochs.count)
            overviewSelection = .init(
                channels: Array(channels[min(firstRow, lastRow)...max(firstRow, lastRow)]),
                epochs: Array(epochs[min(firstColumn, lastColumn)...max(firstColumn, lastColumn)]),
                normalizedRect: CGRect(
                    x: CGFloat(firstColumn) / CGFloat(epochs.count),
                    y: CGFloat(firstRow) / CGFloat(channels.count),
                    width: CGFloat(lastColumn - firstColumn + 1) / CGFloat(epochs.count),
                    height: CGFloat(lastRow - firstRow + 1) / CGFloat(channels.count)
                )
            )
            model.selectChannels([])
            overviewBrush = nil
            showsSelectionDetails = true
        case .channels, .epochs:
            if model.selectedChannels.count == 1 { onNavigate(model.selectedChannels.first, nil) }
            if model.selectedEpochs.count == 1 { onNavigate(nil, model.selectedEpochs.first) }
            clearOverviewSelection()
            showsSelectionDetails = true
        case nil:
            break
        }
    }

    /// Maps an overview y coordinate to a clamped displayed row, not a channel identity.
    private func overviewRow(at y: CGFloat, rowHeight: CGFloat, count: Int) -> Int {
        min(max(Int((y - overviewHeaderHeight) / rowHeight), 0), max(count - 1, 0))
    }

    /// Maps an overview x coordinate to a clamped displayed column, not an epoch identity.
    private func overviewColumn(at x: CGFloat, cellWidth: CGFloat, count: Int) -> Int {
        min(max(Int((x - overviewLeftWidth) / cellWidth), 0), max(count - 1, 0))
    }

    /// Draws visible detail cells plus a small margin, then paints pinned labels above them.
    /// Grouping rectangles by style limits drawing overhead for large matrices.
    private func drawDetailMatrix(
        context: inout GraphicsContext,
        channels: [Int],
        epochs: [Int],
        viewportSize: CGSize
    ) {
        guard !channels.isEmpty, !epochs.isEmpty else { return }
        let contentBounds = CGRect(
            x: 0, y: 0,
            width: leftWidth + CGFloat(epochs.count) * cellWidth,
            height: headerHeight + CGFloat(channels.count) * rowHeight
        )
        let visible = CGRect(
            origin: CGPoint(
                x: max(matrixScrollOffset.x, 0),
                y: max(matrixScrollOffset.y, 0)
            ),
            size: viewportSize
        ).intersection(contentBounds)
        // Translate viewport pixels to visible cell indices. The extra cell on either
        // side avoids gaps at partially visible edges while scrolling.
        let firstColumn = max(0, Int(floor((visible.minX - leftWidth) / cellWidth)) - 1)
        let lastColumn = min(epochs.count - 1, Int(ceil((visible.maxX - leftWidth) / cellWidth)) + 1)
        let firstRow = max(0, Int(floor((visible.minY - headerHeight) / rowHeight)) - 1)
        let lastRow = min(channels.count - 1, Int(ceil((visible.maxY - headerHeight) / rowHeight)) + 1)
        let columnRange = firstColumn...max(firstColumn, lastColumn)
        let rowRange = firstRow...max(firstRow, lastRow)
        let epochDecisions = epochs.map(model.resolvedEpochDecision)

        context.fill(Path(visible), with: .color(Color(nsColor: .controlBackgroundColor)))
        var greenCells = Path()
        var yellowCells = Path()
        var redCells = Path()
        var interpolatedCells = Path()
        var selectedCells = Path()
        var rejectedCells = Path()
        var overrideOutlines = Path()
        var selectedOutline = Path()

        for row in rowRange {
            let y = headerHeight + CGFloat(row) * rowHeight
            let channel = channels[row]
            if model.selectedChannels.contains(channel) {
                context.fill(Path(CGRect(x: visible.minX, y: y, width: visible.width, height: rowHeight)),
                             with: .color(.accentColor.opacity(0.12)))
            }
            for column in columnRange {
                let epoch = epochs[column]
                let id = PSADecisionCellID(channelIndex: channel, epochIndex: epoch)
                let x = leftWidth + CGFloat(column) * cellWidth
                let rect = CGRect(x: x + 1, y: y + 1, width: cellWidth - 2, height: rowHeight - 2)
                if model.recordingInterpolatedChannels.contains(channel) || model.resolvedCellDecision(id) == .interpolate {
                    interpolatedCells.addRect(rect)
                } else {
                    let goodness = model.integratedGoodness(channel: channel, epoch: epoch)
                    switch goodness {
                    case 75...: greenCells.addRect(rect)
                    case 45..<75: yellowCells.addRect(rect)
                    default: redCells.addRect(rect)
                    }
                }
                if model.selectedChannels.contains(channel) || model.selectedEpochs.contains(epoch) {
                    selectedCells.addRect(rect)
                }
                if model.cellOverrides[id] != nil {
                    overrideOutlines.addRect(rect.insetBy(dx: 1, dy: 1))
                }
                if model.selectedCell == id {
                    selectedOutline.addRect(rect.insetBy(dx: 0.5, dy: 0.5))
                }
                if epochDecisions[column] == .reject {
                    rejectedCells.addRect(rect)
                }
            }
        }
        context.fill(greenCells, with: .color(.green.opacity(0.86)))
        context.fill(yellowCells, with: .color(.yellow.opacity(0.86)))
        context.fill(redCells, with: .color(.red.opacity(0.86)))
        context.fill(interpolatedCells, with: .color(.blue.opacity(0.9)))
        context.fill(selectedCells, with: .color(.accentColor.opacity(0.18)))
        context.fill(rejectedCells, with: .color(.black.opacity(0.18)))
        context.stroke(overrideOutlines, with: .color(.primary), lineWidth: 2)
        context.stroke(selectedOutline, with: .color(.accentColor), lineWidth: 3)

        // Pin epoch identity to the top of the visible viewport.
        let pinnedY = visible.minY
        context.fill(
            Path(CGRect(x: visible.minX, y: pinnedY, width: visible.width, height: headerHeight)),
            with: .color(Color(nsColor: .controlBackgroundColor))
        )
        for column in columnRange {
            let epoch = epochs[column]
            let x = leftWidth + CGFloat(column) * cellWidth
            guard x + cellWidth >= visible.minX + leftWidth else { continue }
            let goodness = model.epochGoodness(epoch)
            let category = model.preparation.segments[epoch].category
            context.draw(Text(category).font(.system(size: 8)).foregroundColor(.secondary),
                         in: CGRect(x: x + 2, y: pinnedY + 8, width: cellWidth - 4, height: 15))
            let badge = CGRect(x: x + 1, y: pinnedY + 30, width: cellWidth - 2, height: 18)
            context.fill(Path(badge), with: .color((epochDecisions[column] == .reject ? Color.red : psaHealthColor(goodness)).opacity(0.9)))
            if epochDecisions[column] == .reject {
                context.fill(Path(badge), with: .color(.black.opacity(0.28)))
            }
            let artifactDetails = model.preparation.artifactEventsByEpoch[epoch, default: []]
            if let statusIcon = model.epochStatusIcon(for: epoch) {
                var icon = context.resolve(Image(systemName: statusIcon.rawValue))
                if artifactDetails.isEmpty {
                    icon.shading = .color(.white)
                } else if artifactDetails.allSatisfy(\.isCorrected) {
                    icon.shading = .color(.purple)
                } else if artifactDetails.contains(where: { !$0.hasCorrection }) {
                    icon.shading = .color(.orange)
                } else {
                    icon.shading = .color(.gray)
                }
                context.draw(icon, at: CGPoint(x: badge.midX, y: badge.midY), anchor: .center)
            }
            context.draw(Text("\(epoch + 1)").font(.system(size: 9, design: .monospaced)),
                         at: CGPoint(x: x + cellWidth / 2, y: pinnedY + 60), anchor: .center)
        }

        // Pin channel identity and overall health to the left edge.
        let pinnedX = visible.minX
        context.fill(
            Path(CGRect(x: pinnedX, y: visible.minY, width: leftWidth, height: visible.height)),
            with: .color(Color(nsColor: .controlBackgroundColor))
        )
        for row in rowRange {
            let channel = channels[row]
            let y = headerHeight + CGFloat(row) * rowHeight
            let name = model.preparation.signal.channelNames?.indices.contains(channel) == true
                ? model.preparation.signal.channelNames?[channel] ?? "Ch \(channel + 1)"
                : "Ch \(channel + 1)"
            let overall = model.displayedChannelGoodness(channel)
            let channelColor: Color = model.isChannelInterpolatedAcrossAllEpochs(channel)
                ? .blue : psaHealthColor(overall)
            if model.selectedChannels.contains(channel) {
                context.fill(Path(CGRect(x: pinnedX, y: y, width: leftWidth, height: rowHeight)),
                             with: .color(.accentColor.opacity(0.12)))
            }
            context.draw(Text(name).font(.system(size: 11, design: .monospaced)),
                         at: CGPoint(x: pinnedX + 8, y: y + rowHeight / 2), anchor: .leading)
            context.fill(Path(CGRect(x: pinnedX + 104, y: y + 4, width: 42, height: rowHeight - 8)),
                         with: .color(channelColor))
            context.draw(Text("\(overall)%").font(.system(size: 9).monospacedDigit()).foregroundColor(.white),
                         at: CGPoint(x: pinnedX + 125, y: y + rowHeight / 2), anchor: .center)
        }

        // The upper-left label remains visible at both scroll extremes.
        context.fill(
            Path(CGRect(x: pinnedX, y: pinnedY, width: leftWidth, height: headerHeight)),
            with: .color(Color(nsColor: .controlBackgroundColor))
        )
        context.draw(Text(model.channelHealthScopeLabel).font(.caption.weight(.semibold)),
                     at: CGPoint(x: pinnedX + 76, y: pinnedY + 16), anchor: .center)
    }

    /// Maps detail-canvas dragging through the current sorted/filtered index arrays.
    /// Header drags extend row/column selections; interior drags select individual cells.
    /// Pinned rail hit areas account for the current scroll offset.
    private func handleMatrixDrag(_ value: DragGesture.Value) {
        let channels = displayedDetailChannels
        let epochs = displayedDetailEpochs
        let pinnedX = max(matrixScrollOffset.x, 0)
        let pinnedY = max(matrixScrollOffset.y, 0)
        if dragMode == nil {
            if value.startLocation.x < pinnedX + leftWidth,
               value.startLocation.y >= pinnedY + headerHeight {
                let row = Int((value.startLocation.y - headerHeight) / rowHeight)
                guard channels.indices.contains(row) else { return }
                dragMode = .channels(anchorRow: row)
            } else if value.startLocation.y < pinnedY + headerHeight,
                      value.startLocation.x >= pinnedX + leftWidth {
                let column = Int((value.startLocation.x - leftWidth) / cellWidth)
                guard epochs.indices.contains(column) else { return }
                dragMode = .epochs(anchorColumn: column)
            } else if value.startLocation.x >= leftWidth, value.startLocation.y >= headerHeight {
                dragMode = .cell
            } else {
                return
            }
        }
        switch dragMode {
        case .channels(let anchor):
            let current = min(max(Int((value.location.y - headerHeight) / rowHeight), 0), channels.count - 1)
            model.selectChannels(Set(channels[min(anchor, current)...max(anchor, current)]))
        case .epochs(let anchor):
            let current = min(max(Int((value.location.x - leftWidth) / cellWidth), 0), epochs.count - 1)
            model.selectEpochs(Set(epochs[min(anchor, current)...max(anchor, current)]))
        case .cell:
            let column = Int((value.location.x - leftWidth) / cellWidth)
            let row = Int((value.location.y - headerHeight) / rowHeight)
            guard channels.indices.contains(row), epochs.indices.contains(column) else { return }
            model.selectCell(.init(channelIndex: channels[row], epochIndex: epochs[column]))
        case nil:
            break
        }
    }

    /// Chooses the inspector for the most specific active selection, or shows empty-state help.
    private var inspector: some View {
        Group {
            if overviewSelection != nil {
                overviewActions
            } else if !model.selectedChannels.isEmpty {
                channelSelectionInspector
            } else if !model.selectedEpochs.isEmpty {
                epochSelectionInspector
            } else if let id = model.selectedCell {
                cellInspector(id)
            } else {
                Text("Select a cell, a header, or an area to inspect evidence and make decisions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Shows one cell’s evidence, artifact history, and manual cell/epoch controls.
    /// Custom Bindings read override dictionaries and route writes through model methods.
    private func cellInspector(_ id: PSADecisionCellID) -> some View {
        let epoch = id.epochIndex
        let category = model.preparation.segments[epoch].category
        return VStack(alignment: .leading, spacing: 8) {
            if !category.isEmpty {
                Text(category).font(.caption).foregroundStyle(.secondary)
                    .help("Event flag: \(model.preparation.segments[epoch].sourceCode)")
            }
            cellEpochOutcome(epoch)
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    Text("Cell").frame(width: 34, alignment: .leading)
                    Picker("Cell decision", selection: Binding(
                        get: { model.cellOverrides[id] ?? .automatic },
                        set: { model.setCellDecision($0, for: id) }
                    )) {
                        Text("Auto").tag(PSACellDecision.automatic)
                        Text("Keep").tag(PSACellDecision.keep)
                        Text("Interp.").tag(PSACellDecision.interpolate)
                    }
                    .labelsHidden()
                    .help("Applies only to this channel in this epoch. Explicit decisions override the channel slider.")
                }
                HStack(spacing: 6) {
                    Text("Epoch").frame(width: 34, alignment: .leading)
                    Picker("Epoch decision", selection: Binding(
                        get: { model.epochOverrides[epoch] ?? .automatic },
                        set: { model.setEpochDecision($0, epoch: epoch) }
                    )) {
                        Text("Auto").tag(PSAEpochDecision.automatic)
                        Text("Keep").tag(PSAEpochDecision.keep)
                        Text("Reject").tag(PSAEpochDecision.reject)
                    }
                    .labelsHidden()
                    .help("Applies to the whole trial. Explicit Keep or Reject overrides automatic epoch exclusions.")
                }
            }
            .pickerStyle(.segmented).controlSize(.small).font(.caption)

            Menu("Whole channel…") {
                Button("Keep Across Epochs") {
                    model.setChannelDecision(.keep, channels: [id.channelIndex])
                }
                Button("Interpolate Across Epochs") {
                    model.setChannelDecision(.interpolate, channels: [id.channelIndex])
                }
                Button("Return to Automatic Across Epochs") {
                    model.setChannelDecision(.automatic, channels: [id.channelIndex])
                }
            }
            .controlSize(.small)
            .help("Changes this channel in every epoch, not recording-wide Channel Health.")

            Divider()
            artifactCorrectionInfo(epochs: [epoch])
            let artifacts = model.preparation.artifactEventsByEpoch[epoch, default: []]
            if !artifacts.isEmpty {
                DisclosureGroup("Artifact events (\(artifacts.count))", isExpanded: $showsArtifactDetails) {
                    artifactDetailsView(epoch: epoch).padding(.top, 4)
                }
                .font(.caption)
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Explains whether an epoch contributes to the average and why; detailed interpolation
    /// feasibility is shown once instead of duplicating its generic rejection reason.
    private func cellEpochOutcome(_ epoch: Int) -> some View {
        let rejected = model.resolvedEpochDecision(epoch) == .reject
        let feasibility = model.interpolationFeasibilityReason(epoch: epoch)
        let reasons = model.rejectionReasons(for: epoch).filter {
            $0 != "Interpolation infeasible" && $0 != "Too many bad channels"
        }
        return VStack(alignment: .leading, spacing: 4) {
            Label(rejected ? "Excluded from average" : "Kept for average",
                  systemImage: rejected ? "xmark.circle.fill" : "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(rejected ? Color.red : .green)
            if !reasons.isEmpty {
                Text(reasons.map {
                    $0 == "Segment Health"
                        ? "Epoch health \(model.epochGoodness(epoch))% < \(Int(model.epochRejectionHealthThreshold))%"
                        : $0
                }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            }
            if let feasibility {
                // Show the actionable limit once, rather than a generic reason
                // followed by the same condition in a second warning.
                Text(feasibility).font(.caption).foregroundStyle(.orange)
            }
            if model.epochOverrides[epoch] == .keep {
                Text("Manual Keep overrides automatic exclusions.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// Shows unique artifact correction counts for all epochs or a selected subset.
    /// ViewThatFits switches from a horizontal to vertical layout when space is limited.
    private func artifactCorrectionInfo(epochs: Set<Int>? = nil) -> some View {
        let summary = model.artifactCorrectionSummary(for: epochs)
        return VStack(alignment: .leading, spacing: 3) {
            Text(epochs == nil ? "Artifacts across reviewed epochs" : "Epoch artifacts")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            if summary.eventCount == 0 {
                Text(summary.statusText).font(.caption2).foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { artifactCorrectionCounts(summary) }.fixedSize()
                    VStack(alignment: .leading, spacing: 2) { artifactCorrectionCounts(summary) }
                }
                if epochs == nil {
                    Text("In \(summary.affectedEpochs) epoch\(summary.affectedEpochs == 1 ? "" : "s") · not channel-specific")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption2)
        .help("Counts unique artifact events. Corrected means the recorded cleaning method was applied, not that every channel is artifact-free. Select a cell or single epoch and expand artifact events for method and RMS evidence.")
    }

    /// Emits only nonzero correction-state labels. ViewBuilder lets multiple conditional
    /// views form one reusable piece of SwiftUI content.
    @ViewBuilder
    private func artifactCorrectionCounts(_ summary: PSAArtifactCorrectionSummary) -> some View {
        if summary.corrected > 0 {
            Label("\(summary.corrected) corrected", systemImage: "checkmark.circle.fill").foregroundStyle(.purple)
        }
        if summary.uncorrected > 0 {
            Label("\(summary.uncorrected) uncorrected", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
        }
        if summary.disabled > 0 {
            Label("\(summary.disabled) correction disabled", systemImage: "slash.circle.fill").foregroundStyle(.secondary)
        }
    }

    /// Summarizes rejection outcomes/reasons for selected epochs and explains manual Keep.
    /// Reason counts overlap when multiple rules reject the same epoch.
    private func selectedEpochRejectionSummary(_ epochs: Set<Int>) -> some View {
        let rejected = epochs.filter { model.resolvedEpochDecision($0) == .reject }
        let reasons = model.rejectionReasonSummaries(for: epochs)
        return VStack(alignment: .leading, spacing: 5) {
            Label(
                epochs.count == 1
                    ? (rejected.isEmpty ? "Kept for average" : "Excluded from average")
                    : "\(epochs.count - rejected.count) kept · \(rejected.count) excluded",
                systemImage: rejected.isEmpty ? "checkmark.circle" : "exclamationmark.triangle.fill"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(rejected.isEmpty ? Color.secondary : .red)
            ForEach(reasons) { summary in
                HStack(alignment: .firstTextBaseline) {
                    Text(summary.reason == "Segment Health"
                         ? "Segment Health below \(Int(model.epochRejectionHealthThreshold))%"
                         : summary.reason)
                    Spacer(minLength: 4)
                    if epochs.count > 1 {
                        Text("\(summary.count)").monospacedDigit()
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            if reasons.count > 1 && epochs.count > 1 {
                Text("Reasons apply to whole epochs and can overlap.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if epochs.contains(where: { model.epochOverrides[$0] == .keep }) {
                Text("Manual Keep overrides automatic epoch exclusions; interpolation still requires valid neighbors.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// Offers whole-channel decisions across every epoch while keeping recording-wide health separate.
    private var channelSelectionInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(model.selectedChannels.count) channel\(model.selectedChannels.count == 1 ? "" : "s") selected")
                .font(.headline)
            Text(model.selectedChannels.sorted().map { channelName($0) }.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(4)
            artifactCorrectionInfo()
            Text("Rejecting a channel here means interpolating it within every kept epoch; it does not change recording-wide Channel Health.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Reject Selected Channels (Interpolate)") {
                model.setChannelDecision(.interpolate, channels: model.selectedChannels)
            }
            .buttonStyle(.borderedProminent)
            Button("Keep Selected Channels") {
                model.setChannelDecision(.keep, channels: model.selectedChannels)
            }
            Button("Return Selected to Automatic") {
                model.setChannelDecision(.automatic, channels: model.selectedChannels)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Offers whole-epoch decisions and shows selected trials’ artifact/feasibility evidence.
    private var epochSelectionInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(model.selectedEpochs.count) epoch\(model.selectedEpochs.count == 1 ? "" : "s") selected")
                .font(.headline)
            Text(model.selectedEpochs.sorted().map { "#\($0 + 1) \(model.preparation.segments[$0].category)" }.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(5)
            selectedEpochRejectionSummary(model.selectedEpochs)
            artifactCorrectionInfo(epochs: model.selectedEpochs)
            if model.selectedEpochs.count == 1, let epoch = model.selectedEpochs.first,
               model.preparation.artifactEventsByEpoch[epoch]?.isEmpty == false {
                DisclosureGroup("Artifact event details", isExpanded: $showsArtifactDetails) {
                    artifactDetailsView(epoch: epoch).padding(.top, 4)
                }
                .font(.caption)
            }
            let interpolationWarnings = Set(model.selectedEpochs.compactMap {
                model.interpolationFeasibilityReason(epoch: $0)
            })
            if !interpolationWarnings.isEmpty {
                Label(interpolationWarnings.sorted().joined(separator: ", "), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            Button("Reject Selected Epochs") {
                model.setEpochDecision(.reject, epochs: model.selectedEpochs)
            }
            .buttonStyle(.borderedProminent)
            Button("Keep Selected Epochs") {
                model.setEpochDecision(.keep, epochs: model.selectedEpochs)
            }
            Button("Return Selected to Automatic") {
                model.setEpochDecision(.automatic, epochs: model.selectedEpochs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Returns a supplied channel name or a one-based fallback label for missing metadata.
    private func channelName(_ channel: Int) -> String {
        model.reviewChannelName(channel)
    }

    private func cellHealthAndMeasurements(_ id: PSADecisionCellID) -> some View {
        let epoch = id.epochIndex
        let channel = id.channelIndex
        let reviewed = model.preparation.evidence[epoch][channel]
        let raw = model.preparation.rawEvidence[epoch][channel]
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Health").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    healthRow("Channel in epoch", Int(model.localGoodness(channel: channel, epoch: epoch)))
                    healthRow(model.channelHealthScopeLabel, model.displayedChannelGoodness(channel))
                    healthRow("Epoch health", model.epochGoodness(epoch))
                    healthRow("Integrated cell", model.integratedGoodness(channel: channel, epoch: epoch))
                }
            }
            Divider()
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Measurements").font(.headline)
                    Text("Source")
                    Text("Reviewed")
                }
                .fontWeight(.semibold)
                .help("Source values precede reference and baseline correction.")
                measurementRow("Min (µV)", raw?.minimumMicrovolts, reviewed?.minimumMicrovolts)
                measurementRow("Max (µV)", raw?.maximumMicrovolts, reviewed?.maximumMicrovolts)
                measurementRow("Max slope (µV/sample)", raw?.maximumSlopeMicrovoltsPerSample, reviewed?.maximumSlopeMicrovoltsPerSample)
                measurementRow("Max accel. (µV/sample²)", raw?.maximumAccelerationMicrovoltsPerSample, reviewed?.maximumAccelerationMicrovoltsPerSample)
            }
        }
        .font(.callout.monospacedDigit())
        .fixedSize(horizontal: false, vertical: true)
    }

    private func healthRow(_ label: String, _ score: Int) -> some View {
        GridRow {
            Text(label)
            Text("\(score)%").gridColumnAlignment(.trailing)
        }
    }

    private func measurementRow(_ label: String, _ source: Double?, _ reviewed: Double?) -> some View {
        GridRow {
            Text(label).gridColumnAlignment(.leading)
            Text(source?.formatted(.number.precision(.fractionLength(1))) ?? "—")
            Text(reviewed?.formatted(.number.precision(.fractionLength(1))) ?? "—")
        }
    }

    /// Lists artifact event timing and correction evidence for an epoch. Conditional
    /// ViewBuilder content allows an epoch with no events to produce no rows.
    @ViewBuilder
    private func artifactDetailsView(epoch: Int) -> some View {
        let details = model.preparation.artifactEventsByEpoch[epoch, default: []]
        if !details.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(details) { detail in
                    VStack(alignment: .leading, spacing: 2) {
                        Label {
                            Text("\(detail.label) at \(String(format: "%+.0f ms", detail.relativeTimeSeconds * 1000))")
                        } icon: {
                            Image(systemName: detail.isCorrected ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(detail.isCorrected ? Color.purple : (detail.hasCorrection ? .gray : .orange))
                        }
                        .font(.caption)
                        if detail.isCorrected {
                            let method = detail.method ?? "Correction"
                            if let before = detail.inputRMSMicrovolts,
                               let after = detail.outputRMSMicrovolts,
                               let change = detail.rmsChangeFraction {
                                Text("\(method) applied · RMS \(String(format: "%.1f", before)) → \(String(format: "%.1f", after)) µV · \(String(format: "%.0f%%", change * 100)) reduction")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("\(method) applied · health cap not applied")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else if detail.hasCorrection {
                            Text("Correction is available but disabled · Segment Health capped at 50%")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Uncorrected · Segment Health capped at 50%")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// Shows the selected cell’s identity/outcome and a toggle for the details pane.
    private var selectionSummary: some View {
        HStack(spacing: 8) {
            if let cell = model.selectedCell {
                let segment = model.preparation.segments[cell.epochIndex]
                Text("\(channelName(cell.channelIndex)) · Epoch \(cell.epochIndex + 1) · \(segment.category)")
                    .lineLimit(1)
                Text(model.resolvedEpochDecision(cell.epochIndex) == .reject ? "Excluded from average" : "Kept for average")
                    .foregroundStyle(model.resolvedEpochDecision(cell.epochIndex) == .reject ? Color.red : .secondary)
            } else {
                Text(isFloating
                     ? "Click a cell to navigate and inspect its evidence."
                     : "Click a cell to inspect evidence and make decisions.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if hasInspectionSelection {
                Button(showsSelectionDetails ? "Hide Details" : "Show Details") {
                    showsSelectionDetails.toggle()
                }
            }
        }
        .font(.caption).frame(height: 22)
    }

    /// Builds navigation, progress, and averaging controls. Disables averaging during work
    /// or when no epochs remain, using callbacks supplied by the owning workspace.
    private var footer: some View {
        HStack {
            Button(isFloating ? "Configure…" : "Back", action: onBack).disabled(isApplying)
            Spacer()
            if isApplying || isRunningFullChannelHealth {
                if let progress {
                    ProgressView(value: progress)
                        .controlSize(.small)
                        .frame(width: 90)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(progressMessage ?? (isRunningFullChannelHealth ? "Running full Channel Health…" : "Applying decisions and averaging…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(isFloating ? "Hide" : "Cancel", action: onCancel).disabled(isApplying)
            Button("Average \(model.keptEpochCount) Epochs", action: onAverage)
                .keyboardShortcut(.defaultAction)
                .disabled(isApplying || isRunningFullChannelHealth || model.keptEpochCount == 0)
        }
    }

}

func psaHealthColor(_ goodness: Int) -> Color {
    switch goodness {
    case 75...: return .green
    case 45..<75: return .yellow
    default: return .red
    }
}
