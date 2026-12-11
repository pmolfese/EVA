//
//  WaveformSupportingTypes.swift
//  EVA
//
//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.
//
//  Supporting value types, enums, and small views extracted from WaveformView.swift
//  during the L5 view-decomposition refactor. These are internal (same-module) so
//  WaveformView continues to see them unchanged.
//

import SwiftUI
import AppKit


/// Which channels the scalp-topography correlation uses. Bad channels are always
/// excluded.
enum ArtifactTopographyChannelScope: CaseIterable, Hashable, Identifiable {
    case allGood
    case topN
    case channelSet

    /// Use the enum case itself as stable picker identity.
    var id: Self { self }

    /// Display label for the topography channel-selection scope.
    var label: String {
        switch self {
        case .allGood:     return "All good channels"
        case .topN:        return "Top N by amplitude"
        case .channelSet:  return "Channel set"
        }
    }
}

enum ArtifactDefinitionPanel: String, CaseIterable, Identifiable {
    case waveforms = "Waveforms"
    case topography = "Topography"

    /// Stable identity for an artifact-definition tab.
    var id: String { rawValue }
}

enum ArtifactDefinitionResultSource: Equatable {
    case waveform
    case topography

    /// Short name of the definition method shown with its result.
    var displayName: String {
        switch self {
        case .waveform: return "Waveform"
        case .topography: return "Topography"
        }
    }

    /// Name used when confirming which definition result to accept.
    var confirmationName: String {
        switch self {
        case .waveform: return "Waveform"
        case .topography: return "Topography"
        }
    }

    /// SF Symbol name representing waveform or topography definition.
    var systemImage: String {
        switch self {
        case .waveform: return "waveform.path"
        case .topography: return "circle.grid.3x3.fill"
        }
    }
}

/// Sortable columns in the Wavelet Explorer's candidate table.
enum WaveletCandidateSortColumn: String, CaseIterable, Identifiable {
    case rank = "#"
    case peakTime = "Peak"
    case duration = "Duration"
    case score = "Score"
    case channel = "Peak Ch"
    case level = "Level"
    case contributingChannels = "Contrib"
    case type = "Type"

    /// Stable identity for a sortable candidate column.
    var id: String { rawValue }

    /// Rank reads naturally low-to-high; the rest are most interesting
    /// largest-first, except the categorical ones which read alphabetically.
    var sortsAscendingByDefault: Bool {
        switch self {
        case .rank, .peakTime, .channel, .type: return true
        case .duration, .score, .level, .contributingChannels: return false
        }
    }
}

enum WaveletExplorerChannelScope: String, CaseIterable, Identifiable {
    case visibleGood = "Visible Good"
    case allGood = "All Good"
    case all = "All Channels"
    case ocular = "Ocular"

    /// Stable identity for a wavelet channel-scope choice.
    var id: String { rawValue }
}

enum FilterLineNoiseMode: String, CaseIterable, Identifiable, Sendable {
    case off = "Off"
    case notch = "IIR Notch"
    case adaptiveCleanLine = "CleanLine"

    /// Stable identity for a line-noise treatment choice.
    var id: String { rawValue }
}

struct WaveletArtifactExplorerLogLine: Identifiable {
    let id = UUID()
    var title: String
    var detail: String
}

/// A PNS channel synthesized from one or more ICA components.
struct SyntheticPNSChannel: Identifiable {
    let id = UUID()
    /// Display name — defaults to "ICA" + sorted component numbers, e.g. "ICA13".
    var name: String
    /// Time course at `samplingRate`, formed by summing selected component activations.
    /// The ICA synthesis caller currently retains the analysis sampling rate.
    let samples: [Float]
    let samplingRate: Double
    /// The ICA component indices (0-based) that were summed to produce this channel.
    let sourceComponents: [Int]
}

/// Snapshot of the artifact-template controls that affect a full scan. Topography
/// mode/scope are excluded because they refresh live without a rescan.
struct ArtifactScanSignature: Equatable {
    var eventCode: String
    var clickedChannel: Int?
    var channelScope: ArtifactTemplateChannelScope
    var customChannels: String
    var threshold: Double
    var windowSeconds: Double
    var downsampleRate: Double
    var mergeWindowSeconds: Double
    var waveformStretchRange: Double
    var polarity: ArtifactTemplatePolarity
    var range: ClosedRange<Int>?
}

/// A toolbar button face that draws its own fixed-size rounded-rect chrome so
/// that every control — whether a plain Button or a Menu — renders at an
/// identical size regardless of how the system button/menu styles add padding.
struct ToolbarIcon: View {
    let name: String
    /// When set, renders this SF Symbol instead of the custom `name` asset —
    /// for entries that don't have a bespoke icon in Assets.xcassets yet.
    var systemName: String? = nil
    var label: String? = nil
    var isActive: Bool = false
    var inactiveForeground: Color = .primary

    private let size = CGSize(width: 77, height: 58)
    /// Whether the toolbar face should reserve space for a nonempty caption.
    private var hasLabel: Bool {
        label?.isEmpty == false
    }

    /// Draw consistent toolbar chrome, icon and optional caption independently of Button/Menu styles.
    var body: some View {
        VStack(spacing: hasLabel ? 3 : 0) {
            iconImage
                .frame(width: hasLabel ? 24 : 33, height: hasLabel ? 24 : 33)
                .foregroundStyle(isActive ? Color.white : inactiveForeground)

            if let label, !label.isEmpty {
                Text(label.uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(isActive ? Color.white : inactiveForeground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: size.width - 10, height: 10)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive
                      ? Color.accentColor
                      : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
        .contentShape(Rectangle())
    }

    /// Choose a system symbol when supplied, otherwise load the named custom asset.
    @ViewBuilder
    private var iconImage: some View {
        if let systemName {
            Image(systemName: systemName).renderingMode(.template).resizable().scaledToFit()
        } else {
            Image(name).renderingMode(.template).resizable().scaledToFit()
        }
    }
}


struct ICADebugSignalStats {
    let channelCount: Int
    let sampleCount: Int
    let sampledValueCount: Int
    let mean: Double
    let rms: Double
    let p50Abs: Double
    let p95Abs: Double
    let p99Abs: Double
    let maxAbs: Double
    let maxAbsChannel: Int?

    /// Format sampled signal diagnostics into one compact report line.
    var summary: String {
        let channelText = maxAbsChannel.map { "Ch \($0 + 1)" } ?? "n/a"
        return [
            "\(channelCount) ch",
            "\(sampleCount) samples",
            "sampled \(sampledValueCount)",
            "mean \(Self.format(mean))",
            "RMS \(Self.format(rms))",
            "p50|x| \(Self.format(p50Abs))",
            "p95|x| \(Self.format(p95Abs))",
            "p99|x| \(Self.format(p99Abs))",
            "max|x| \(Self.format(maxAbs)) (\(channelText))"
        ].joined(separator: "; ")
    }

    /// Estimate signal amplitude statistics from finite samples in a clipped range.
    /// Use a stride targeting roughly 200,000 values; extrema and percentiles describe
    /// the sampled subset, not necessarily every value in the recording.
    static func make(signal: MFFSignalData, sampleRange: ClosedRange<Int>? = nil) -> Self {
        let channelCount = signal.data.count
        let sampleCount = signal.data.first?.count ?? 0
        guard channelCount > 0, sampleCount > 0 else {
            return ICADebugSignalStats(
                channelCount: channelCount,
                sampleCount: sampleCount,
                sampledValueCount: 0,
                mean: 0,
                rms: 0,
                p50Abs: 0,
                p95Abs: 0,
                p99Abs: 0,
                maxAbs: 0,
                maxAbsChannel: nil
            )
        }

        let range = sampleRange ?? 0...(sampleCount - 1)
        let lower = min(max(range.lowerBound, 0), sampleCount - 1)
        let upper = min(max(range.upperBound, lower), sampleCount - 1)
        let rangeCount = upper - lower + 1
        let sampleBudget = 200_000
        let sampleStride = max((rangeCount * max(channelCount, 1)) / sampleBudget, 1)

        var sampledAbsValues: [Double] = []
        sampledAbsValues.reserveCapacity(min(sampleBudget, rangeCount * channelCount / sampleStride + channelCount))
        var sum = 0.0
        var sumSquares = 0.0
        var count = 0
        var maxAbs = 0.0
        var maxAbsChannel: Int?

        for channelIndex in signal.data.indices {
            let channel = signal.data[channelIndex]
            guard !channel.isEmpty else { continue }
            let channelUpper = min(upper, channel.count - 1)
            guard channelUpper >= lower else { continue }

            for sample in stride(from: lower, through: channelUpper, by: sampleStride) {
                let value = Double(channel[sample])
                guard value.isFinite else { continue }
                let absValue = abs(value)
                sampledAbsValues.append(absValue)
                sum += value
                sumSquares += value * value
                count += 1

                if absValue > maxAbs {
                    maxAbs = absValue
                    maxAbsChannel = channelIndex
                }
            }
        }

        guard count > 0 else {
            return ICADebugSignalStats(
                channelCount: channelCount,
                sampleCount: sampleCount,
                sampledValueCount: 0,
                mean: 0,
                rms: 0,
                p50Abs: 0,
                p95Abs: 0,
                p99Abs: 0,
                maxAbs: 0,
                maxAbsChannel: nil
            )
        }

        sampledAbsValues.sort()
        return ICADebugSignalStats(
            channelCount: channelCount,
            sampleCount: sampleCount,
            sampledValueCount: count,
            mean: sum / Double(count),
            rms: sqrt(sumSquares / Double(count)),
            p50Abs: SignalStatistics.percentile(sampledAbsValues, fraction: 0.50),
            p95Abs: SignalStatistics.percentile(sampledAbsValues, fraction: 0.95),
            p99Abs: SignalStatistics.percentile(sampledAbsValues, fraction: 0.99),
            maxAbs: maxAbs,
            maxAbsChannel: maxAbsChannel
        )
    }

    /// Format a finite diagnostic amplitude in microvolts with precision based on magnitude.
    private static func format(_ value: Double) -> String {
        guard value.isFinite else { return "nan" }
        if abs(value) >= 100 {
            return String(format: "%.1f uV", value)
        }
        if abs(value) >= 10 {
            return String(format: "%.2f uV", value)
        }
        return String(format: "%.3f uV", value)
    }
}

struct HorizontalViewport: Equatable {
    let offsetX: CGFloat
    let width: CGFloat
}

struct WaveformDisplayedEventsCache {
    struct Key: Equatable {
        let signalURLPath: String
        let signalType: String
        let signalEvents: EventTrackEventSignature
        let userMarkers: [WaveformUserMarkerSignature]
        let artifactEvents: EventTrackEventSignature
        let definedArtifacts: [WaveformDefinedArtifactSignature]
        let epochSegments: WaveformEpochSegmentSignature
        let includeContinuousOverlays: Bool
        let includeArtifactOverlays: Bool
        let mapContinuousOverlaysIntoEpochs: Bool

        static let empty = Key(
            signalURLPath: "",
            signalType: "",
            signalEvents: .empty,
            userMarkers: [],
            artifactEvents: .empty,
            definedArtifacts: [],
            epochSegments: .empty,
            includeContinuousOverlays: false,
            includeArtifactOverlays: false,
            mapContinuousOverlaysIntoEpochs: false
        )
    }

    let key: Key
    let events: [MFFEvent]

    static let empty = WaveformDisplayedEventsCache(key: .empty, events: [])
}

struct WaveformUserMarkerSignature: Equatable {
    let idHash: Int
    let timeSeconds: Double
    let note: String
}

struct WaveformHoverInfo {
    let channelLabel: String
    let valueMicrovolts: Double
    let timeText: String
    let location: CGPoint
}

/// Projects a continuous-recording marker into an epoch's display timeline.
/// Artifact markers may represent a window rather than an instantaneous point;
/// in that case a marker is retained whenever the window overlaps the epoch and
/// is pinned to the nearest epoch edge when its original center is outside.
nonisolated enum EpochedOverlayEventMapper {
    /// Map a continuous event onto one concatenated epoch’s display timeline.
    /// Require its point or supplied overlap window to intersect the epoch, clamp the
    /// displayed anchor to epoch bounds and give each projected event a distinct ID.
    static func map(
        _ event: MFFEvent,
        into segment: EpochSegment,
        samplingRate: Double,
        overlapWindowSeconds: Double? = nil
    ) -> MFFEvent? {
        guard samplingRate > 0 else { return nil }
        let epochSampleCount = segment.endSample - segment.startSample + 1
        guard epochSampleCount > 0 else { return nil }

        let epochStartSeconds = segment.sourceTimeSeconds
            - Double(segment.stimulusOffsetSamples) / samplingRate
        let epochEndSeconds = epochStartSeconds + Double(epochSampleCount) / samplingRate

        if let overlapWindowSeconds, overlapWindowSeconds > 0 {
            let halfWindow = overlapWindowSeconds / 2
            let eventStartSeconds = event.centerTimeSeconds - halfWindow
            let eventEndSeconds = event.centerTimeSeconds + halfWindow
            guard eventEndSeconds >= epochStartSeconds,
                  eventStartSeconds <= epochEndSeconds else {
                return nil
            }
        } else {
            guard event.beginTimeSeconds >= epochStartSeconds,
                  event.beginTimeSeconds < epochEndSeconds else {
                return nil
            }
        }

        let offsetSamples = Int(((event.beginTimeSeconds - epochStartSeconds) * samplingRate).rounded())
        let displaySample = min(max(segment.startSample + offsetSamples, segment.startSample), segment.endSample)
        let displayTime = Double(displaySample) / samplingRate
        return MFFEvent(
            id: "epoched-overlay-\(segment.id)-\(event.id)",
            code: event.code,
            label: event.label,
            eventDescription: event.eventDescription,
            cell: event.cell,
            beginTimeSeconds: displayTime,
            rawBeginTime: event.rawBeginTime,
            sourceFile: event.sourceFile,
            durationSeconds: event.durationSeconds,
            timeAnchor: event.timeAnchor
        )
    }
}

struct WaveformDefinedArtifactSignature: Equatable {
    let id: UUID
    let events: EventTrackEventSignature
}

struct WaveformEpochSegmentSignature: Equatable {
    let count: Int
    let firstID: EpochSegment.ID?
    let middleID: EpochSegment.ID?
    let lastID: EpochSegment.ID?

    static let empty = WaveformEpochSegmentSignature(segments: [])

    /// Capture count and first/middle/last segment IDs as a lightweight cache signature.
    /// This does not compare every segment or all of its timing metadata.
    init(segments: [EpochSegment]) {
        count = segments.count
        let middleIndex = segments.isEmpty ? nil : segments.index(segments.startIndex, offsetBy: segments.count / 2)
        firstID = segments.first?.id
        middleID = middleIndex.map { segments[$0].id }
        lastID = segments.last?.id
    }
}

struct EventSummary: Identifiable {
    let code: String
    let count: Int
    var detail: String? = nil
    var searchText: String = ""
    var searchFields: [PSAEventSearchField: String] = [:]
    /// Identify an event summary by its code.
    var id: String { code }
}

enum PSAEventSearchField: String, CaseIterable {
    case code = "Code"
    case label = "Label"
    case description = "Description"
    case cell = "Cell"
    case source = "Source"

    /// Parse a case-insensitive search-field alias after trimming whitespace and colons.
    /// The failable initializer returns nil for an unknown field name.
    init?(alias: String) {
        switch alias
            .trimmingCharacters(in: CharacterSet(charactersIn: ":").union(.whitespacesAndNewlines))
            .lowercased() {
        case "code", "codes":
            self = .code
        case "label", "labels":
            self = .label
        case "description", "descriptions", "desc":
            self = .description
        case "cell", "cells":
            self = .cell
        case "source", "sources", "file", "files":
            self = .source
        default:
            return nil
        }
    }
}

struct PSAEventSearchFilter {
    let field: PSAEventSearchField?
    let value: String
}

struct EpochCategorySummary: Identifiable {
    let category: String
    let count: Int
    let color: Color

    /// Identify a category-summary row by category name.
    var id: String { category }
}

struct AveragedTopomapSample: Identifiable {
    let category: String
    let sample: Int
    let latencySeconds: Double
    let colorIndex: Int

    /// Identify a topomap sample by category and sample index.
    var id: String { "\(category)-\(sample)" }
}

nonisolated struct PSAExclusionSummary: Sendable, Equatable {
    /// What happened to one category's candidate epochs.
    ///
    /// Note that these DO NOT sum to the global counters. One event can feed
    /// several categories at once — its own code plus any pooled group it
    /// belongs to — so a single dropped event is debited from every category it
    /// would have contributed to. The global counters count events; these count
    /// per-category contributions.
    nonisolated struct CategoryTally: Sendable, Equatable {
        var candidates = 0
        var accepted = 0
        /// Reason label → count, using the same labels as
        /// `skippedArtifactBreakdown` plus the non-artifact rejection causes.
        var reasons: [String: Int] = [:]

        /// Count this category’s candidates that are no longer accepted, floored at zero.
        var excluded: Int { max(candidates - accepted, 0) }
    }

    var candidateEvents = 0
    var acceptedEpochs = 0
    var outputSegments = 0
    /// Frozen alongside the decisions used to produce the displayed average.
    struct MatrixRejectionLog: Equatable, Sendable {
        var reasonCounts: [String: Int] = [:]
        var trials: [String] = []
    }
    var matrixRejectionLog: MatrixRejectionLog?
    var skippedLabeledBadSegments = 0
    var skippedArtifacts = 0
    var skippedArtifactBreakdown: [String: Int] = [:]
    var skippedTimingMarkers = 0
    var skippedOutOfBounds = 0
    var timingAdjusted = 0
    var rejectedForTooManyBadChannels = 0
    var badChannelCount = 0
    /// Per-category breakdown. Empty for packages segmented before EVA started
    /// recording it.
    var perCategory: [String: CategoryTally] = [:]

    /// True when categories overlap, i.e. some event fed more than one category
    /// and the per-category candidate counts therefore sum past
    /// `candidateEvents`. Pooled category groups always cause this, because a
    /// group only ever pools codes that are themselves selected categories.
    var categoriesOverlap: Bool {
        perCategory.values.reduce(0) { $0 + $1.candidates } > candidateEvents
    }

    /// Count accepted epochs remaining after manually labeled-bad exclusions.
    var keptEpochs: Int {
        max(acceptedEpochs - skippedLabeledBadSegments, 0)
    }

    /// Sum recorded rejection counters across build and labeled-bad exclusion reasons.
    var excludedEpochs: Int {
        skippedLabeledBadSegments + skippedArtifacts + skippedTimingMarkers + skippedOutOfBounds + rejectedForTooManyBadChannels
    }

    /// Whether any recorded rejection counter contributes to the exclusion total.
    var hasExclusions: Bool {
        excludedEpochs > 0
    }

    /// Records what one named reason excluded, per category, after the build.
    ///
    /// Trial exclusion happens at *averaging* time, after `accepted` has already
    /// counted every epoch that survived the build, so a trial removed here has
    /// to be debited from `accepted` as well as attributed to a reason. Without
    /// the debit, `categoryRejections` would report the trial as `included` and
    /// the retention bars would claim a trial the average never saw.
    ///
    /// **Idempotent per reason**, and it has to be: a post-processing toggle
    /// re-averages from a summary that already carries this reason's counts, and
    /// an incrementing version would grow them on every toggle until the file
    /// claimed more exclusions than it had trials. So this *sets* the reason to
    /// `countsByCategory` — restoring whatever it debited last time first —
    /// rather than adding to it. A category dropping to zero has the reason
    /// removed, not left at 0, since a reason that excluded nothing is noise in
    /// the retention story.
    mutating func recordExclusions(_ countsByCategory: [String: Int], reason: String) {
        for category in Set(perCategory.keys).union(countsByCategory.keys) {
            var tally = perCategory[category] ?? CategoryTally()
            let previous = tally.reasons[reason] ?? 0
            let now = countsByCategory[category] ?? 0
            guard previous != 0 || now != 0 else { continue }

            tally.accepted = max(tally.accepted + previous - now, 0)
            if now > 0 {
                tally.reasons[reason] = now
            } else {
                tally.reasons.removeValue(forKey: reason)
            }
            perCategory[category] = tally
        }
    }

    /// The per-category tallies as the record `eva.xml` already knows how to
    /// write. Without this a segmented export keeps only its survivors, and
    /// nothing downstream — a reload, a QuickLook preview, `RecordingCombiner` —
    /// can say how many trials a category started with.
    var categoryRejections: [CategoryRejection] {
        perCategory
            .filter { $0.value.candidates > 0 }
            .map { name, tally in
                CategoryRejection(
                    category: name,
                    total: tally.candidates,
                    included: tally.accepted,
                    reasons: tally.reasons.filter { $0.value > 0 }
                )
            }
            .sorted { $0.category < $1.category }
    }
}

nonisolated struct PSABuildResult {
    let signal: MFFSignalData
    let segments: [EpochSegment]
    let message: String
    /// Channel index → number of epochs that flagged it bad, when per-epoch
    /// bad-channel interpolation was enabled. Empty when the feature was off.
    var epochBadChannelCounts: [Int: Int] = [:]
    /// Number of source trials evaluated, including jobs later rejected.
    var totalEpochsEvaluated: Int = 0
    /// Epochs dropped entirely for exceeding the bad-channel-fraction limit.
    /// NOTE: these three fields describe the RAW (pre-average) build only —
    /// `average()`/`postProcessed()` below construct fresh `PSABuildResult`s
    /// that don't carry them forward. Callers that need this after averaging
    /// must capture it from the raw `buildEpochs()` result directly (see
    /// `applyPSA(to:)`), not from `finalResult`.
    var rejectedForTooManyBadChannels: Int = 0
    /// Channels that were flagged bad in every accepted segment that survived
    /// PSA's build stage, using the kept-segment numbering shown to the user.
    var epochBadChannelsInAllAcceptedSegments: [Int] = []
    /// Channel index -> 1-based accepted segment numbers where that channel
    /// was flagged bad and therefore interpolated within the segment.
    var interpolatedChannelSegments: [Int: [Int]] = [:]
    /// Channel index -> 1-based segment numbers where the detector found bad
    /// evidence, whether the automatic action was applied or deferred to the
    /// Decision Matrix. Unlike `interpolatedChannelSegments`, this is evidence,
    /// not a claim that samples were already changed.
    var epochBadChannelSegments: [Int: [Int]] = [:]
    /// Zero-based segment index -> automatic rejection reasons shown by the
    /// Decision Matrix. These epochs remain present and can be rescued by an
    /// explicit Keep decision.
    var suggestedRejectedEpochReasons: [Int: [String]] = [:]
    var exclusionSummary = PSAExclusionSummary()

    private func includedTrials(excludedIndices: Set<Int>, partialExclusions: [Int: Set<String>]) -> [EpochSegment] {
        guard !excludedIndices.isEmpty || !partialExclusions.isEmpty else { return segments }
        return segments.enumerated().compactMap { index, segment in
            guard !excludedIndices.contains(index) else { return nil }
            guard let excluded = partialExclusions[index] else { return segment }
            let categories = segment.averageCategories.filter { !excluded.contains($0) }
            guard let first = categories.first else { return nil }
            var kept = segment
            kept.category = first
            kept.additionalCategories = Array(categories.dropFirst())
            return kept
        }
    }

    /// Average each category’s epochs synchronously; callers choose the execution context.
    ///
    /// - Parameter excludedIndices: Indices into `segments` (matching
    ///   `SegmentHealthAnalyzer.segmentID(index:segment:)`'s indexing) to drop
    ///   before averaging — e.g. segments the user manually labeled "Bad" in
    ///   Segment Health, when "Skip if labeled Bad" is on.
    func average(colorIndices: [String: Int], excludedIndices: Set<Int> = [], partialExclusions: [Int: Set<String>] = [:]) -> PSABuildResult? {
        guard signal.samplingRate > 0, !segments.isEmpty,
              let firstSegment = segments.first else { return nil }
        let epochLength = firstSegment.endSample - firstSegment.startSample + 1
        guard epochLength > 0 else { return nil }

        // Exclusions refer to original segment positions. Filter before grouping so a
        // category average and its contributing-trial count use the same survivors.
        let includedSegments = includedTrials(excludedIndices: excludedIndices, partialExclusions: partialExclusions)
        let minChannelLength = signal.data.map(\.count).min() ?? 0
        let validSegments = includedSegments.filter {
            $0.startSample >= 0 && $0.endSample < minChannelLength
                && $0.endSample - $0.startSample + 1 == epochLength
        }
        let groupedSegments = Dictionary(grouping: validSegments.categoryContributions, by: \.category)
        let orderedCategories = groupedSegments.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var averagedData = Array(repeating: [Float](), count: signal.numberOfChannels)
        var averagedEvents: [MFFEvent] = []
        var averagedSegments: [EpochSegment] = []
        var outputStartSample = 0

        for category in orderedCategories {
            guard let validSegs = groupedSegments[category]?.sorted(by: { $0.startSample < $1.startSample }),
                  let representative = validSegs.first else { continue }

            for channelIndex in signal.data.indices {
                var accumulator = [Double](repeating: 0, count: epochLength)
                let channel = signal.data[channelIndex]
                for seg in validSegs {
                    for offset in 0..<epochLength {
                        accumulator[offset] += Double(channel[seg.startSample + offset])
                    }
                }
                let divisor = Double(validSegs.count)
                averagedData[channelIndex].append(contentsOf: accumulator.map { Float($0 / divisor) })
            }

            let stimulusSample = outputStartSample + representative.stimulusOffsetSamples
            let stimulusTime = Double(stimulusSample) / signal.samplingRate
            averagedEvents.append(MFFEvent(
                id: "psa-average-\(category)-\(outputStartSample)",
                code: category,
                beginTimeSeconds: stimulusTime,
                rawBeginTime: String(format: "%.6f", stimulusTime),
                sourceFile: "PSA Average"
            ))
            averagedSegments.append(EpochSegment(
                startSample: outputStartSample,
                endSample: outputStartSample + epochLength - 1,
                stimulusOffsetSamples: representative.stimulusOffsetSamples,
                category: category,
                sourceCode: category,
                sourceTimeSeconds: representative.sourceTimeSeconds,
                colorIndex: colorIndices[category] ?? 0,
                contributingEpochCount: validSegs.reduce(0) { $0 + $1.contributingEpochCount }
            ))
            outputStartSample += epochLength
        }

        guard let totalSamples = averagedData.first?.count, totalSamples > 0 else { return nil }
        let averaged = MFFSignalData(
            signalURL: signal.signalURL,
            signalType: signal.signalType,
            numberOfChannels: signal.numberOfChannels,
            samplingRate: signal.samplingRate,
            duration: Double(totalSamples) / signal.samplingRate,
            recordingStartTime: signal.recordingStartTime,
            events: averagedEvents,
            data: averagedData,
            channelNames: signal.channelNames
        )
        let categoryCount = orderedCategories.count
        let totalEpochs = validSegments.reduce(0) { $0 + $1.contributingEpochCount }
        let msg = "\(categoryCount) categor\(categoryCount == 1 ? "y" : "ies"), \(totalEpochs) epochs averaged"
        return PSABuildResult(signal: averaged, segments: averagedSegments, message: msg)
    }

    /// Signal-to-noise metrics per category, computed from the RAW (pre-average)
    /// single-trial segments — the plus-minus, split-half, and SME measures all
    /// need the individual trials, so this must run on `self` before `average()`
    /// collapses them. Mirrors `average()`’s trial extraction and parallelizes categories
    /// internally; callers choose the execution context.
    ///
    /// - Parameter excludedIndices: same meaning as `average()` — segment indices
    ///   to drop (e.g. manually labeled "Bad") so the SNR matches the average.
    func categorySNR(excludedIndices: Set<Int> = [], partialExclusions: [Int: Set<String>] = [:]) -> [String: SNRMetrics] {
        guard signal.samplingRate > 0, !segments.isEmpty,
              let firstSegment = segments.first else { return [:] }
        let epochLength = firstSegment.endSample - firstSegment.startSample + 1
        guard epochLength > 0 else { return [:] }

        let includedSegments = includedTrials(excludedIndices: excludedIndices, partialExclusions: partialExclusions)
        let groupedSegments = Dictionary(grouping: includedSegments.categoryContributions, by: \.category)
        let minChannelLength = signal.data.map(\.count).min() ?? 0
        let categories = Array(groupedSegments.keys)

        // Categories are independent, so compute them in parallel. Each worker
        // writes only its own slot (distinct index), so the shared buffer needs
        // no lock.
        var metricsByIndex = [SNRMetrics?](repeating: nil, count: categories.count)
        metricsByIndex.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer.baseAddress!
            evaConcurrentPerform(iterations: categories.count) { i in
                guard let segs = groupedSegments[categories[i]] else { return }
                let validSegs = segs.filter {
                    $0.endSample - $0.startSample + 1 == epochLength
                        && $0.startSample >= 0
                        && $0.endSample < minChannelLength
                }
                guard let representative = validSegs.first else { return }

                // trial × channel × sample, matching EpochSNR.metrics(trials:).
                let trials: [[[Float]]] = validSegs.map { seg in
                    signal.data.map { channel in
                        Array(channel[seg.startSample..<(seg.startSample + epochLength)])
                    }
                }
                let baseline = max(min(representative.stimulusOffsetSamples, epochLength), 0)
                (out + i).pointee = EpochSNR.metrics(trials: trials, baselineSampleCount: baseline)
            }
        }

        var result: [String: SNRMetrics] = [:]
        for (i, category) in categories.enumerated() where metricsByIndex[i] != nil {
            result[category] = metricsByIndex[i]
        }
        return result
    }

    /// Apply average reference first, then optional baseline correction synchronously.
    /// Callers choose the execution context; the source result remains a value snapshot.
    func postProcessed(averageReference: Bool, baselineCorrect: Bool, badChannels: Set<Int>) -> PSABuildResult {
        var output = self
        if averageReference { output = output.withAverageReference(excluding: badChannels) }
        if baselineCorrect { output = output.withBaselineCorrection() }
        return output
    }

    /// Return referenced samples with the same segments/message, using good channels for the reference.
    /// The newly constructed result does not carry the raw build’s diagnostic fields forward.
    private func withAverageReference(excluding bad: Set<Int>) -> PSABuildResult {
        let s = Rereferencing.applied(signal, excluding: bad)
        return PSABuildResult(signal: s, segments: segments, message: message)
    }

    /// Subtract each channel’s pre-stimulus mean throughout each epoch when that mean is finite.
    /// Epochs without pre-stimulus samples are left alone; return a fresh result wrapper.
    private func withBaselineCorrection() -> PSABuildResult {
        var data = signal.data
        for segment in segments {
            let preCount = segment.stimulusOffsetSamples
            guard preCount > 0 else { continue }
            let preStart = segment.startSample
            let preEnd = preStart + preCount
            for channel in data.indices {
                guard preEnd <= data[channel].count, segment.endSample < data[channel].count else { continue }
                var sum = 0.0
                for sample in preStart..<preEnd { sum += Double(data[channel][sample]) }
                let baseline = Float(sum / Double(preCount))
                guard baseline.isFinite else { continue }
                for sample in segment.startSample...segment.endSample {
                    data[channel][sample] -= baseline
                }
            }
        }
        let s = signal.replacingSamples(data)
        return PSABuildResult(signal: s, segments: segments, message: message)
    }
}

/// Captures all inputs needed to build PSA epochs off the main thread.
nonisolated struct PSABuildJob: Sendable {
    let signal: MFFSignalData
    let events: [MFFEvent]
    /// Segment value (code/label) → categories that value's epochs are filed
    /// under. Usually one entry (the code's own category); a code that also
    /// belongs to a pooled group carries a second entry for the group's
    /// category, producing a duplicate epoch tagged with each category.
    let categoriesBySegmentValue: [String: [String]]
    /// Regex sub-selection rules — see `EpochingViewModel.categoryRegexRules`.
    /// An event whose code matches a rule's `sourceCode` AND whose
    /// `eventDescription` matches the rule's pattern gets that rule's
    /// category IN ADDITION to whatever `categoriesBySegmentValue` gives it
    /// (possibly nothing, if the source code itself isn't separately selected).
    let categoryRegexRules: [CategoryRegexRule]
    let timingMarkersBySegmentValue: [String: String]
    let timingEventsBySegmentValue: [String: [MFFEvent]]
    let artifactEventsForRejection: [MFFEvent]
    let artifactEventsForRejectionByLabel: [String: [MFFEvent]]
    let preSamples: Int
    let epochLength: Int
    let psaOffset: Double
    let sampleCount: Int
    let colorIndices: [String: Int]
    let skipIfContainsArtifact: Bool
    let artifactRejectionLabel: String
    let timingTolerance: Double
    /// Per-epoch bad-channel detection + interpolation (distinct from the
    /// whole-recording `channels.bad` set below, which is still excluded from
    /// being used as an interpolation source either way).
    let interpolatesBadChannelsPerEpoch: Bool
    let epochBadChannelThresholds: EpochBadChannelThresholds
    let electrodePositions: [Int: SIMD3<Double>]
    let globallyBadChannels: Set<Int>
    /// Preserve raw epoch samples and turn automatic interpolation/rejection
    /// into suggestions for the interactive Decision Matrix.
    var defersBadChannelDecisions = false
    /// Sub-window of the epoch, in seconds relative to the anchor (negative =
    /// before it), within which an artifact must fall to reject the epoch.
    /// `nil` — the default — means the whole epoch counts.
    ///
    /// Intersected with the epoch, so a window wider than the epoch behaves the
    /// same as `nil`. See `EpochingViewModel.effectiveArtifactRejectionWindow`,
    /// which clamps it before it gets here.
    let artifactRejectionWindow: ClosedRange<Double>?

    /// One accepted source event, cheap to compute — everything
    /// EXCEPT the per-channel sample extraction and (optional) per-epoch
    /// bad-channel interpolation, which is the expensive, fully-independent
    /// part done in parallel below.
    private struct AcceptedEpochJob: Sendable {
        let startSample: Int
        let category: String
        let additionalCategories: [String]
        let sourceEventID: String
        let sourceCode: String
        let anchorTimeSeconds: Double
        let segmentValue: String
        let timingMarkerValue: String?
        let suggestedRejectionReasons: [String]
    }

    /// Builds epochs. `progress` (if given) is called after each epoch's slice
    /// finishes processing — `(completed, total)` — so the caller can report a
    /// percentage/count instead of an indeterminate spinner. May be called from
    /// a background thread/task; hop to the main actor inside the closure if
    /// updating UI state directly.
    func buildEpochs(progress: (@Sendable (Int, Int) -> Void)? = nil) async -> PSABuildResult? {
        // Resolve category memberships and schedule each accepted event once.
        var jobs: [AcceptedEpochJob] = []
        var skippedOutOfBounds = 0
        var skippedArtifacts = 0
        var skippedArtifactBreakdown: [String: Int] = [:]
        var skippedTimingMarkers = 0
        var timingAdjusted = 0
        // Per-category tallies. `categories` is resolved at the top of the loop
        // below, before every skip site, so each drop can be debited to exactly
        // the categories it would have fed.
        var perCategory: [String: PSAExclusionSummary.CategoryTally] = [:]
        /// Attribute one rejected event to every category it would have contributed to.
        /// This helper updates per-category reasons; global rejection counters are maintained separately.
        func debit(_ categories: Set<String>, _ reason: String) {
            for category in categories {
                perCategory[category, default: .init()].reasons[reason, default: 0] += 1
            }
        }
        let acquisitionGaps = signal.acquisitionSkipRanges
        let artifactRejectionGroups = artifactEventsForRejectionByLabel.isEmpty
            ? (artifactEventsForRejection.isEmpty ? [:] : [artifactRejectionLabel: artifactEventsForRejection])
            : artifactEventsForRejectionByLabel

        // Compile each rule's pattern once, grouped by the code it applies to,
        // rather than re-compiling per event.
        let regexRulesByCode: [String: [(regex: Regex<AnyRegexOutput>, rule: CategoryRegexRule)]] =
            Dictionary(grouping: categoryRegexRules, by: \.sourceCode).mapValues { rules in
                rules.compactMap { rule in
                    (try? Regex(rule.pattern))
                        .map { rule.isCaseSensitive ? $0 : $0.ignoresCase() }
                        .map { ($0, rule) }
                }
            }

        for event in events {
            let configured = categoriesBySegmentValue[event.code] ?? categoriesBySegmentValue[event.label ?? ""] ?? []
            var categories = Set(configured)
            if let rules = regexRulesByCode[event.code] {
                for entry in rules {
                    let matchText = entry.rule.matchField == .label ? event.label : event.eventDescription
                    guard let matchText, let match = matchText.firstMatch(of: entry.regex) else { continue }
                    categories.insert(entry.rule.resolvedCategoryName(for: match))
                }
            }
            // An event mapping to no category is not a candidate for anything,
            // so it is counted globally but debited from nobody.
            guard !categories.isEmpty else { continue }
            for category in categories {
                perCategory[category, default: .init()].candidates += 1
            }
            let segmentValue: String = categoriesBySegmentValue[event.code] != nil ? event.code : (event.label ?? event.code)
            var suggestedRejectionReasons: [String] = []
            let anchorTimeSeconds: Double
            let timingMarkerValue = timingMarkersBySegmentValue[event.code] ?? timingMarkersBySegmentValue[event.label ?? ""]
            if let timingMarkerValue {
                let candidates = timingEventsBySegmentValue[timingMarkerValue] ?? []
                if let timingEvent = nearestEvent(to: event, in: candidates) {
                    anchorTimeSeconds = timingEvent.beginTimeSeconds
                    timingAdjusted += 1
                } else if defersBadChannelDecisions {
                    // Keep the candidate visible at its original event time;
                    // the missing timing marker is a pre-marked rejection the
                    // operator may inspect and explicitly rescue.
                    anchorTimeSeconds = event.beginTimeSeconds + psaOffset
                    suggestedRejectionReasons.append("Missing timing marker")
                } else {
                    skippedTimingMarkers += 1
                    debit(categories, "Missing timing marker")
                    continue
                }
            } else {
                anchorTimeSeconds = event.beginTimeSeconds + psaOffset
            }
            let correctedSample = Int((anchorTimeSeconds * signal.samplingRate).rounded())
            let startSample = correctedSample - preSamples
            let endSample = startSample + epochLength

            guard startSample >= 0, endSample <= sampleCount else {
                skippedOutOfBounds += 1
                debit(categories, "Out of bounds")
                continue
            }
            // Missing acquisition samples cannot be recovered by interpolation
            // or a manual keep. Never build a trial across them, even when
            // artifact rejection is off or decisions are deferred to review.
            if acquisitionGaps.contains(where: { $0.overlaps(startSample..<endSample) }) {
                skippedArtifacts += 1
                skippedArtifactBreakdown["Acquisition gap", default: 0] += 1
                debit(categories, "Acquisition gap")
                continue
            }
            if skipIfContainsArtifact, !artifactRejectionGroups.isEmpty {
                // Default window is the whole epoch; `artifactRejectionWindow`
                // narrows it, relative to the anchor (t = 0), and can only ever
                // shrink it — an artifact outside the epoch was never a
                // rejection candidate.
                var startSeconds = Double(startSample) / signal.samplingRate
                var endSeconds = Double(endSample) / signal.samplingRate
                if let window = artifactRejectionWindow {
                    startSeconds = max(startSeconds, anchorTimeSeconds + window.lowerBound)
                    endSeconds = min(endSeconds, anchorTimeSeconds + window.upperBound)
                }
                let matchedLabels = startSeconds > endSeconds ? [] : artifactRejectionGroups.compactMap { label, events -> String? in
                    events.contains { $0.overlaps(startSeconds: startSeconds, endSeconds: endSeconds) }
                        ? label : nil
                }
                if !matchedLabels.isEmpty {
                    let sortedLabels = matchedLabels.sorted {
                        $0.localizedStandardCompare($1) == .orderedAscending
                    }
                    let breakdownLabel = sortedLabels.joined(separator: " + ")
                    if defersBadChannelDecisions {
                        suggestedRejectionReasons.append(breakdownLabel)
                    } else {
                        skippedArtifacts += 1
                        skippedArtifactBreakdown[breakdownLabel, default: 0] += 1
                        debit(categories, breakdownLabel)
                        continue
                    }
                }
            }

            guard signal.data.indices.allSatisfy({ signal.data[$0].count >= endSample }) else {
                debit(categories, "Out of bounds")
                continue
            }

            // The first configured name is the individual category. Subsequent names are groups.
            let displayCategory = configured.dropFirst().sorted().first ?? configured.first ?? categories.sorted()[0]
            jobs.append(AcceptedEpochJob(
                startSample: startSample,
                category: displayCategory,
                additionalCategories: categories.subtracting([displayCategory]).sorted(),
                sourceEventID: event.id,
                sourceCode: event.code,
                anchorTimeSeconds: anchorTimeSeconds,
                segmentValue: segmentValue,
                timingMarkerValue: timingMarkerValue,
                suggestedRejectionReasons: suggestedRejectionReasons
            ))
        }

        guard !jobs.isEmpty else { return nil }
        let acceptedJobs = jobs

        // PASS 2 (parallel): each job independently extracts its own channel
        // slice and, if enabled, runs per-epoch bad-channel detection +
        // spherical-spline interpolation — the expensive, fully-independent
        // part (this is what got slower with interpolation on; it's also
        // exactly what parallelizes cleanly, since no job touches another
        // job's data). Indexed by the job's PASS-1 position so PASS 3 can
        // reassemble in the original, deterministic order regardless of which
        // task happens to finish first.
        var slices = [[[Float]]?](repeating: nil, count: acceptedJobs.count)
        var jobBadChannels = [Set<Int>?](repeating: nil, count: acceptedJobs.count)
        let total = acceptedJobs.count
        let progressLock = NSLock()
        // These counters cross concurrency checks manually; every worker update is
        // protected by progressLock. Output buffers use distinct indices instead.
        nonisolated(unsafe) var completed = 0
        nonisolated(unsafe) var rejectedForTooManyBadChannels = 0
        let maxBadChannelsPerEpoch: Int
        if epochBadChannelThresholds.usesAbsoluteBadChannelCount {
            // An explicit integer the user typed; 0 legitimately means "reject
            // any epoch that has a bad channel." Use it verbatim.
            maxBadChannelsPerEpoch = epochBadChannelThresholds.maxBadChannelCount
        } else {
            // Fraction path. Don't let a *positive* fraction silently round down
            // to 0 (0.10 × 4 = 0.4 → 0) on small/low-density nets: that would
            // turn a "tolerate 10% of channels" setting into "reject on any one
            // flagged channel," rejecting every epoch — and with all epochs
            // rejected `buildEpochs` returns nil, so a low-channel or headless
            // segment step silently yields nothing. A fraction of exactly 0 is
            // still an explicit "reject any," matching the absolute-count 0 case.
            let fraction = epochBadChannelThresholds.maxBadChannelFraction
            let rounded = Int((fraction * Double(signal.numberOfChannels)).rounded())
            maxBadChannelsPerEpoch = fraction > 0 ? max(1, rounded) : 0
        }
        // Shared across all workers: identical (target, good-set) pairs recur
        // across most epochs (a bad channel tends to stay bad trial after
        // trial), so caching turns a repeated O(n³) spline solve into an O(1)
        // lookup for every epoch after the first that sees a given combination.
        let weightCache = SphericalSplineWeightCache()
        slices.withUnsafeMutableBufferPointer { out in
            jobBadChannels.withUnsafeMutableBufferPointer { badOut in
                // Each iteration writes a distinct index; bounded to
                // evaMaxWorkers so a large epoch count can't spawn one task
                // per epoch and oversubscribe the machine (this was an
                // unbounded `withTaskGroup` fan-out before — the reported
                // "computer locked up" cause).
                nonisolated(unsafe) let out = out
                nonisolated(unsafe) let badOut = badOut
                evaConcurrentPerform(iterations: acceptedJobs.count) { jobIndex in
                    let job = acceptedJobs[jobIndex]
                    let jobEndSample = job.startSample + epochLength
                    var slice = signal.data.map { Array($0[job.startSample..<jobEndSample]) }
                    if interpolatesBadChannelsPerEpoch {
                        let range = 0..<epochLength
                        let epochBadChannels = EpochBadChannelDetector.detectBadChannels(
                            in: slice,
                            range: range,
                            thresholds: epochBadChannelThresholds,
                            excluding: globallyBadChannels
                        )
                        // Recorded even for a rejected epoch — a channel bad
                        // enough to help reject the epoch is still a
                        // legitimate "bad in this trial" data point for the
                        // escalate-to-globally-bad decision below.
                        badOut[jobIndex] = epochBadChannels
                        if !defersBadChannelDecisions && epochBadChannels.count > maxBadChannelsPerEpoch {
                            // Too messy to trust — reject the whole epoch
                            // instead of interpolating. Skipping the spline
                            // fit here is also the point: it's the expensive
                            // step, and it'd be thrown away regardless.
                            progressLock.lock()
                            rejectedForTooManyBadChannels += 1
                            completed += 1
                            let done = completed
                            progressLock.unlock()
                            progress?(done, total)
                            return
                        }
                        if !defersBadChannelDecisions {
                            EpochBadChannelDetector.interpolate(
                                badChannels: epochBadChannels,
                                in: &slice,
                                range: range,
                                positions: electrodePositions,
                                excludingGloballyBad: globallyBadChannels,
                                weightCache: weightCache
                            )
                        }
                    }
                    out[jobIndex] = slice
                    progressLock.lock()
                    completed += 1
                    let done = completed
                    progressLock.unlock()
                    progress?(done, total)
                }
            }
        }

        // Aggregate detected bad-channel evidence from every evaluated job, including
        // rejected jobs. The accepted-segment dictionaries below separately describe
        // evidence and interpolation in the retained output.
        var epochBadChannelCounts: [Int: Int] = [:]
        if interpolatesBadChannelsPerEpoch {
            for badSet in jobBadChannels {
                guard let badSet else { continue }
                for channel in badSet {
                    epochBadChannelCounts[channel, default: 0] += 1
                }
            }
        }

        // PASS 3 (sequential, cheap concatenation): reassemble in job order.
        var epochedData = Array(repeating: [Float](), count: signal.numberOfChannels)
        var epochedEvents: [MFFEvent] = []
        var segments: [EpochSegment] = []
        var interpolatedChannelSegments: [Int: [Int]] = [:]
        var epochBadChannelSegments: [Int: [Int]] = [:]
        var suggestedRejectedEpochReasons: [Int: [String]] = [:]
        var outputStartSample = 0

        for (jobIndex, job) in jobs.enumerated() {
            // Pass 2 leaves a job's slice nil only when it rejected the epoch
            // for having too many bad channels; jobs carry their category, so
            // that rejection is attributed here rather than under the lock.
            guard let slice = slices[jobIndex] else {
                debit(Set([job.category] + job.additionalCategories), "Too many bad channels")
                continue
            }
            for category in [job.category] + job.additionalCategories {
                perCategory[category, default: .init()].accepted += 1
            }
            // User-visible segment numbers are one-based after rejected slices are removed.
            // Dictionary keys for suggested epoch rejection remain zero-based array positions.
            let acceptedSegmentNumber = segments.count + 1
            var suggestedReasons = job.suggestedRejectionReasons
            if defersBadChannelDecisions,
               let badSet = jobBadChannels[jobIndex],
               badSet.count > maxBadChannelsPerEpoch {
                suggestedReasons.append("Too many bad channels")
            }
            if !suggestedReasons.isEmpty {
                suggestedRejectedEpochReasons[segments.count] = suggestedReasons
            }
            if interpolatesBadChannelsPerEpoch, let badSet = jobBadChannels[jobIndex], !badSet.isEmpty {
                for channel in badSet.sorted() {
                    epochBadChannelSegments[channel, default: []].append(acceptedSegmentNumber)
                    if !defersBadChannelDecisions {
                        interpolatedChannelSegments[channel, default: []].append(acceptedSegmentNumber)
                    }
                }
            }
            for channelIndex in epochedData.indices {
                epochedData[channelIndex].append(contentsOf: slice[channelIndex])
            }

            let epochStart = outputStartSample
            // The output timeline concatenates retained epochs. Store both this display
            // position and the original anchor time so later analysis can recover provenance.
            let stimulusSample = epochStart + preSamples
            let stimulusTime = Double(stimulusSample) / signal.samplingRate
            epochedEvents.append(MFFEvent(
                id: "psa-\(jobIndex)-\(job.sourceEventID)",
                code: job.category,
                beginTimeSeconds: stimulusTime,
                rawBeginTime: String(format: "%.6f", stimulusTime),
                sourceFile: job.timingMarkerValue.map { "PSA: \(job.segmentValue) via \($0)" } ?? "PSA: \(job.segmentValue)"
            ))
            segments.append(EpochSegment(
                startSample: epochStart,
                endSample: epochStart + epochLength - 1,
                stimulusOffsetSamples: preSamples,
                category: job.category,
                sourceCode: job.sourceCode,
                sourceTimeSeconds: job.anchorTimeSeconds,
                colorIndex: colorIndices[job.category] ?? 0,
                contributingEpochCount: 1,
                additionalCategories: job.additionalCategories
            ))
            outputStartSample += epochLength
        }

        let accepted = segments.count
        guard let totalSamples = epochedData.first?.count, totalSamples > 0 else { return nil }

        let epochedSignal = MFFSignalData(
            signalURL: signal.signalURL,
            signalType: "\(signal.signalType) Epochs",
            numberOfChannels: signal.numberOfChannels,
            samplingRate: signal.samplingRate,
            duration: Double(totalSamples) / signal.samplingRate,
            recordingStartTime: signal.recordingStartTime,
            events: epochedEvents,
            data: epochedData,
            channelNames: signal.channelNames
        )
        var message = "\(accepted) epochs"
        if skippedArtifacts > 0 { message += ", \(skippedArtifacts) skipped for \(artifactRejectionLabel)" }
        if timingAdjusted > 0 { message += ", \(timingAdjusted) timing adjusted" }
        if skippedTimingMarkers > 0 { message += ", \(skippedTimingMarkers) missing timing marker" }
        if skippedOutOfBounds > 0 { message += ", \(skippedOutOfBounds) out of bounds" }
        if interpolatesBadChannelsPerEpoch {
            message += ", \(epochBadChannelCounts.count) channel\(epochBadChannelCounts.count == 1 ? "" : "s") bad in at least one epoch"
            if rejectedForTooManyBadChannels > 0 {
                message += ", \(rejectedForTooManyBadChannels) epoch\(rejectedForTooManyBadChannels == 1 ? "" : "s") rejected for too many bad channels"
            }
        }
        let epochBadChannelsInAllAcceptedSegments = accepted > 0
            ? epochBadChannelSegments.keys.sorted().filter { epochBadChannelSegments[$0]?.count == accepted }
            : []
        return PSABuildResult(
            signal: epochedSignal,
            segments: segments,
            message: message,
            epochBadChannelCounts: epochBadChannelCounts,
            totalEpochsEvaluated: jobs.count,
            rejectedForTooManyBadChannels: rejectedForTooManyBadChannels,
            epochBadChannelsInAllAcceptedSegments: epochBadChannelsInAllAcceptedSegments,
            interpolatedChannelSegments: interpolatedChannelSegments,
            epochBadChannelSegments: epochBadChannelSegments,
            suggestedRejectedEpochReasons: suggestedRejectedEpochReasons,
            exclusionSummary: PSAExclusionSummary(
                candidateEvents: events.count,
                acceptedEpochs: accepted,
                outputSegments: segments.count,
                skippedArtifacts: skippedArtifacts,
                skippedArtifactBreakdown: skippedArtifactBreakdown,
                skippedTimingMarkers: skippedTimingMarkers,
                skippedOutOfBounds: skippedOutOfBounds,
                timingAdjusted: timingAdjusted,
                rejectedForTooManyBadChannels: rejectedForTooManyBadChannels,
                badChannelCount: epochBadChannelCounts.count,
                perCategory: perCategory
            )
        )
    }

    /// Find the closest timing marker, breaking equal distances toward the earlier marker.
    /// A positive tolerance restricts candidates; a nonpositive tolerance imposes no distance limit.
    private func nearestEvent(to event: MFFEvent, in candidates: [MFFEvent]) -> MFFEvent? {
        let within = timingTolerance > 0
            ? candidates.filter { abs($0.beginTimeSeconds - event.beginTimeSeconds) <= timingTolerance }
            : candidates
        return within.min { lhs, rhs in
            let ld = abs(lhs.beginTimeSeconds - event.beginTimeSeconds)
            let rd = abs(rhs.beginTimeSeconds - event.beginTimeSeconds)
            return ld == rd ? lhs.beginTimeSeconds < rhs.beginTimeSeconds : ld < rd
        }
    }
}

struct MFFExportSnapshot: Sendable {
    let signal: MFFSignalData
    let segments: [EpochSegment]
    let kind: MFFExportKind
    var locationOverride: EEGLocationOverride? = nil
}

enum MFFSplitSelection {
    case left
    case right
    case both
}

struct MFFSplitOutput: Sendable {
    let segment: MFFSignalSplitSegment
    let url: URL
}

/// Ensure the selected export URL ends in an MFF extension, preserving an existing case variant.
func normalizedMFFPackageURL(_ url: URL) -> URL {
    url.pathExtension.lowercased() == "mff" ? url : url.appendingPathExtension("mff")
}

struct WaveformRightClickMonitor: NSViewRepresentable {
    var onRightClick: (CGPoint) -> Void

    /// Create the AppKit event-monitor owner that survives SwiftUI view updates.
    func makeCoordinator() -> Coordinator {
        Coordinator(onRightClick: onRightClick)
    }

    /// Create the coordinate-reference view, attach it to the coordinator and install monitoring.
    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.view = view
        context.coordinator.installIfNeeded()
        return view
    }

    /// Refresh the callback/view reference when SwiftUI updates this representable.
    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.onRightClick = onRightClick
        context.coordinator.view = nsView
        context.coordinator.installIfNeeded()
    }

    /// Remove the local event monitor when SwiftUI dismantles the native view.
    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class MonitorView: NSView {
        /// Use a top-left origin so AppKit points agree with the surrounding SwiftUI coordinates.
        override var isFlipped: Bool { true }
    }

    final class Coordinator {
        weak var view: NSView?
        var onRightClick: (CGPoint) -> Void
        private var monitor: Any?

        /// Retain the callback for clicks inside the monitored view.
        init(onRightClick: @escaping (CGPoint) -> Void) {
            self.onRightClick = onRightClick
        }

        /// Release the AppKit monitor if the coordinator is destroyed before explicit dismantling.
        deinit {
            uninstall()
        }

        /// Install one local right-click observer scoped to this view’s window and bounds.
        /// Return the original event so observing it does not consume normal AppKit handling.
        func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
                guard let self = self,
                      let view = self.view,
                      event.window === view.window else {
                    return event
                }
                // Convert window coordinates into the monitored view’s flipped local coordinates
                // before deciding whether the click belongs to this waveform region.
                let point = view.convert(event.locationInWindow, from: nil)
                if view.bounds.contains(point) {
                    self.onRightClick(point)
                }
                return event
            }
        }

        /// Remove the event observer if installed and clear its token; safe to call repeatedly.
        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}

struct ICAProgressUpdate: Sendable {
    var fraction: Double
    var message: String
}

/// Progress update from `PSABuildJob.buildEpochs(progress:)` — how many of the
/// job's epochs have finished their (parallel) per-channel slice/interpolation.
struct EpochBuildProgress: Sendable {
    var completed: Int
    var total: Int
    /// Convert completed/total into progress, using zero when the total is not positive.
    var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
}


enum ArtifactTemplateChannelScope: String, CaseIterable, Identifiable {
    case clickedChannel = "Clicked Channel"
    case ocularChannels = "Ocular Channels"
    case visibleChannels = "Visible Channels"
    case allChannels = "All Channels"
    case specificChannels = "Specific Channels"

    /// Stable identity for artifact-template channel-scope selection.
    var id: String { rawValue }
}

/// `nonisolated` so the pipeline layer can read it without a main-actor hop —
/// `HistoryStepSummary` renders a recorded `segmentField` off the view.
nonisolated enum PSASegmentField: String, CaseIterable, Identifiable {
    case code = "Code"
    case label = "Label"
    case artifact = "Artifacts"

    /// Stable identity for the event field used to create PSA categories.
    var id: String { rawValue }
}



enum BCGDetectionMethod: String, CaseIterable, Identifiable, Sendable {
    case periodicity    = "periodicity"
    case spatialPCA     = "spatialPCA"
    case cardiacPowerMap = "cardiacPowerMap"
    case hemisphericTopography = "hemisphericTopography"
    case virtualECGPCA  = "virtualECGPCA"
    case panTompkinsProxy = "panTompkinsProxy"
    case qrsLocking     = "qrsLocking"
    case cwlRegression  = "cwlRegression"
    case surrogatePCAS  = "surrogatePCAS"

    /// Stable stored identity of this BCG method.
    nonisolated var id: String { rawValue }

    /// True for methods that directly correct the signal from an external
    /// reference (no beat/event detection step). The BCG sheet skips the
    /// shared event-code/threshold/window controls and swaps the action
    /// button to "Correct" for these.
    nonisolated var isDirectCorrection: Bool {
        self == .cwlRegression || self == .surrogatePCAS
    }

    /// True for a correction that consumes beats it did not detect.
    ///
    /// PCA-S is a *correction* fed by whatever already found the beats — BCG
    /// detection here, or ECG/QRS detection — so the sheet keeps the detector
    /// controls out of its way but must not let it run with nothing to lock to.
    /// CWL, the other direct correction, needs no beats at all.
    nonisolated var requiresDetectedBeats: Bool {
        self == .surrogatePCAS
    }

    /// Compact method name for the BCG picker.
    nonisolated var tabLabel: String {
        switch self {
        case .periodicity:      return "Periodicity"
        case .spatialPCA:       return "Spatial PCA"
        case .cardiacPowerMap:  return "Power Map"
        case .hemisphericTopography: return "L/R Topography"
        case .virtualECGPCA:    return "Virtual ECG"
        case .panTompkinsProxy: return "Pan-Tompkins"
        case .qrsLocking:       return "QRS Lock"
        case .cwlRegression:    return "CWL"
        case .surrogatePCAS:    return "PCA-S"
        }
    }

    /// User-facing description of this detection or correction method.
    nonisolated var summary: String {
        switch self {
        case .periodicity:
            return "Bandpass the EEG to the cardiac band, compute the Global Field Power, and find peaks. Exploits the fact that BCG repeats at a stable heart rate — no exemplar needed."
        case .spatialPCA:
            return "Derive the dominant spatial map of BCG from a highlighted exemplar window (or the first 30 s), project the full recording onto it, and detect peaks. Works even when beat morphology varies."
        case .cardiacPowerMap:
            return "Identify which channels carry the most cardiac-band energy, compute a power-weighted time series, and detect peaks. Good when BCG is focal to a subset of electrodes."
        case .hemisphericTopography:
            return "Exploits the characteristic left/right polarity reversal of the pulse artifact over anterior-temporal/facial electrodes: estimate BCG as the difference between right- and left-hemisphere channel-group averages, then detect peaks of that single trace. No ECG required. Select Right and Left channel sets below."
        case .virtualECGPCA:
            return "Collapse the BCG-channel group to a single \u{201C}virtual ECG\u{201D} by taking the first principal component across those channels, then run Pan-Tompkins QRS detection on it. Averages out channel-specific noise — generalizes FMRIB/OBS's best-channel step to a channel group. Select a BCG channel set below."
        case .panTompkinsProxy:
            return "Run the Pan-Tompkins QRS backbone (bandpass → derivative → squaring → moving-window integration → adaptive thresholding) directly on the BCG-channel group. The high-amplitude proxy deflection has a sharp transient the QRS detector locks onto. Select a BCG channel set below."
        case .qrsLocking:
            return "Offset each detected R-wave by a fixed mechanical delay. Requires ECG / QRS detection to be active. The lag from QRS to BCG onset is typically 200–400 ms — adjust to align peaks."
        case .surrogatePCAS:
            return "Surrogate-source separation (PCA-S), a Berg–Scherg source-informed spatial filter. Models the recording as a fixed brain model plus a small BCG topography dictionary found from the detected beats, fits both at once, and reconstructs only the brain part. The brain block is regularized and the artifact block is not — that asymmetry is what separates them. Unlike template subtraction it removes only what the brain model cannot explain, so evoked responses are distorted less. Needs 3D electrode coordinates and detected beats. This is a native Swift reconstruction from the published manuscripts (see citation), not a port of any reference implementation."
        case .cwlRegression:
            return "Carbon-wire-loop (CWL) correction: no detection step. Each EEG channel is regressed against the selected CWL reference channels at a small range of time lags and the fit is subtracted, in a sliding window that adapts to slowly drifting coupling. Requires CWL leads imported as PNS channels."
        }
    }

    /// Compact author-year form of `reference`, for the inline description
    /// under the method picker where a full citation would swamp the summary.
    /// `nil` where the method is a heuristic with no specific source paper.
    nonisolated var referenceShort: String? {
        switch self {
        case .periodicity:      return "GFP: Lehmann & Skrandies (1980)"
        case .spatialPCA:       return "PCA basis: Niazy et al. (2005)"
        case .cardiacPowerMap:  return nil
        case .hemisphericTopography: return "Iannotti et al. (2015)"
        case .virtualECGPCA:    return "Niazy et al. (2005); Pan & Tompkins (1985)"
        case .panTompkinsProxy: return "Pan & Tompkins (1985)"
        case .qrsLocking:       return "Allen et al. (1998)"
        case .cwlRegression:    return "Masterton et al. (2007)"
        case .surrogatePCAS:    return "Rusiniak et al. (2022); Berg & Scherg (1994)"
        }
    }

    /// Full APA citation(s) for the method this detector builds on, for the
    /// help popover. These name the source of the *technique* being applied —
    /// EVA's detectors are original Swift implementations, and several methods
    /// combine or adapt a published approach rather than reproduce it exactly.
    /// `nil` where the method is a heuristic with no specific source paper.
    nonisolated var reference: String? {
        switch self {
        case .periodicity:
            return "Lehmann, D., & Skrandies, W. (1980). Reference-free identification of components of checkerboard-evoked multichannel potential fields. Electroencephalography and Clinical Neurophysiology, 48(6), 609–621. https://doi.org/10.1016/0013-4694(80)90419-8"
        case .spatialPCA:
            return "Niazy, R. K., Beckmann, C. F., Iannetti, G. D., Brady, J. M., & Smith, S. M. (2005). Removal of FMRI environment artifacts from EEG data using optimal basis sets. NeuroImage, 28(3), 720–737. https://doi.org/10.1016/j.neuroimage.2005.06.067"
        case .cardiacPowerMap:
            return nil
        case .hemisphericTopography:
            return "Iannotti, G. R., Pittau, F., Michel, C. M., Vulliemoz, S., & Grouiller, F. (2015). Pulse artifact detection in simultaneous EEG–fMRI recording based on EEG map topography. Brain Topography, 28(1), 21–32. https://doi.org/10.1007/s10548-014-0409-z"
        case .virtualECGPCA:
            return "Niazy, R. K., Beckmann, C. F., Iannetti, G. D., Brady, J. M., & Smith, S. M. (2005). Removal of FMRI environment artifacts from EEG data using optimal basis sets. NeuroImage, 28(3), 720–737. https://doi.org/10.1016/j.neuroimage.2005.06.067\n\nPan, J., & Tompkins, W. J. (1985). A real-time QRS detection algorithm. IEEE Transactions on Biomedical Engineering, BME-32(3), 230–236. https://doi.org/10.1109/TBME.1985.325532"
        case .panTompkinsProxy:
            return "Pan, J., & Tompkins, W. J. (1985). A real-time QRS detection algorithm. IEEE Transactions on Biomedical Engineering, BME-32(3), 230–236. https://doi.org/10.1109/TBME.1985.325532"
        case .qrsLocking:
            return "Allen, P. J., Polizzi, G., Krakow, K., Fish, D. R., & Lemieux, L. (1998). Identification of EEG events in the MR scanner: The problem of pulse artifact and a method for its subtraction. NeuroImage, 8(3), 229–239. https://doi.org/10.1006/nimg.1998.0361"
        case .surrogatePCAS:
            return "Rusiniak, M., Bornfleth, H., Cho, J.-H., Wolak, T., Ille, N., Berg, P., & Scherg, M. (2022). EEG-fMRI: Ballistocardiogram artifact reduction by surrogate method for improved source localization. Frontiers in Neuroscience, 16, 842420. https://doi.org/10.3389/fnins.2022.842420\n\nBerg, P., & Scherg, M. (1994). A multiple source approach to the correction of eye artifacts. Electroencephalography and Clinical Neurophysiology, 90(3), 229–241. https://doi.org/10.1016/0013-4694(94)90094-9"
        case .cwlRegression:
            return "Masterton, R. A. J., Abbott, D. F., Fleming, S. W., & Jackson, G. D. (2007). Measurement and reduction of motion and ballistocardiogram artefacts from simultaneous EEG and fMRI recordings. NeuroImage, 37(1), 202–211. https://doi.org/10.1016/j.neuroimage.2007.02.060"
        }
    }

    /// Cited once in the help popover as shared background: the paper that
    /// established the BCG/pulse artifact problem these methods all address.
    nonisolated static let backgroundReference = "Allen, P. J., Polizzi, G., Krakow, K., Fish, D. R., & Lemieux, L. (1998). Identification of EEG events in the MR scanner: The problem of pulse artifact and a method for its subtraction. NeuroImage, 8(3), 229–239. https://doi.org/10.1006/nimg.1998.0361"
}
