//
//  GradientViewModel.swift
//  EVA
//
//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.
//
//  L4 store for the fMRI gradient-artifact-removal domain. The store holds the
//  domain's parameters, run state, and corrected outputs; WaveformView still
//  drives the apply/clear orchestration (it is deeply coupled to the recording,
//  TR markers, and the ICA / filter / artifact stages) and reads/writes the store.
//
//  Every method here runs on one of EVA's three clean-room engines under
//  `EVA/Gradient/` — `GradientAAS`, `LocalTemplateArtifactCorrector`,
//  or `GradientTemplateCorrector`. See docs/provenance/README.md.
//

import SwiftUI

/// How many optimal-basis-set components the FASTR family removes, as a flat
/// choice for a picker. Maps onto `GradientOBSMode`.
enum GradientOBSSelection: String, CaseIterable, Identifiable, Sendable {
    case off
    case automatic
    case fixed

    var id: String { rawValue }

    /// Display name for the optimal-basis-set component-selection mode.
    var label: String {
        switch self {
        case .off: return "Off"
        case .automatic: return "Automatic"
        case .fixed: return "Fixed"
        }
    }
}

/// How the FASTR family picks the donor epochs a template is built from, beyond
/// what the method itself implies.
enum GradientDonorRanking: String, CaseIterable, Identifiable, Sendable {
    case methodDefault
    case squaredCorrelation

    var id: String { rawValue }

    /// Short display name for the donor-ranking override.
    var label: String {
        switch self {
        case .methodDefault: return "Default"
        case .squaredCorrelation: return "Squared r"
        }
    }

    /// Explains the method-default and squared-correlation donor choices.
    var help: String {
        switch self {
        case .methodDefault:
            return "Use the selected method's own donor rule: nearest epochs in time for FASTR, correlation ranking for FARM, motion-informed neighbourhoods for Moosmann."
        case .squaredCorrelation:
            return "Rank candidates by squared correlation instead, so a strongly anti-correlated epoch qualifies as readily as a strongly correlated one."
        }
    }
}

/// Presets are conveniences; the start and end fields remain directly editable.
enum GradientProtectionWindowPreset: String, CaseIterable, Identifiable {
    case brief, standard, broad, sustained, preAndPost, custom
    var id: String { rawValue }
    var milliseconds: Range<Double>? {
        switch self {
        case .brief: return 0..<400
        case .standard: return 0..<800
        case .broad: return 0..<1200
        case .sustained: return 0..<2000
        case .preAndPost: return -200..<800
        case .custom: return nil
        }
    }
    var label: String {
        switch self {
        case .brief: return "0–400 ms"
        case .standard: return "0–800 ms"
        case .broad: return "0–1200 ms"
        case .sustained: return "0–2000 ms"
        case .preAndPost: return "−200–800 ms"
        case .custom: return "Custom"
        }
    }
}

/// How FASTR obtains the distinct acquisition times within one TR.
enum GradientAcquisitionTimingMode: String, CaseIterable, Identifiable, Sendable {
    case wholeVolume
    case slicesAndMultiband
    case acquisitionGroupCount
    case jsonSidecar

    var id: String { rawValue }

    /// Names the source of acquisition timing within one scanner repetition (TR).
    var label: String {
        switch self {
        case .wholeVolume: return "Whole TR"
        case .slicesAndMultiband: return "Slices + MB"
        case .acquisitionGroupCount: return "Group count"
        case .jsonSidecar: return "JSON"
        }
    }
}

/// Alignment defaults keyed to how the EEG and scanner clocks were acquired.
enum GradientSynchronizationProfile: String, CaseIterable, Identifiable, Sendable {
    case scannerSlaved
    case independentClocks
    case custom

    var id: String { rawValue }

    /// Names the clock-synchronization profile that chooses alignment defaults.
    var label: String {
        switch self {
        case .scannerSlaved: return "Scanner-slaved"
        case .independentClocks: return "Independent clocks"
        case .custom: return "Custom"
        }
    }
}

private struct GradientAcquisitionTimingDocument: Decodable {
    var totalSlices: Int?
    var multibandFactor: Int?
    var acquisitionGroupCount: Int?
    var acquisitionGroupOffsetsSeconds: [Double]?
    var acquisitionGroupOffsetsFractionOfTR: [Double]?
    var sliceTiming: [Double]?
    var multibandAccelerationFactor: Int?

    enum CodingKeys: String, CodingKey {
        case totalSlices
        case multibandFactor
        case acquisitionGroupCount
        case acquisitionGroupOffsetsSeconds
        case acquisitionGroupOffsetsFractionOfTR
        case sliceTiming = "SliceTiming"
        case multibandAccelerationFactor = "MultibandAccelerationFactor"
    }
}

/// What a gradient run does with the stretches of data it could not correct
/// reliably (ROADMAP MRI-1). Serialized as `unreliableEvents`, so a replay marks
/// — or deliberately does not mark — the same spans the original run did.
enum GradientUnreliablePolicy: String, CaseIterable, Identifiable, Sendable {
    /// Write each merged span as a duration-bearing `MRI_GRAD_UNRELIABLE`
    /// event on the corrected signal, where PSA can reject on it.
    case markEvents = "mark"
    /// Report the spans in the run details and audit log only.
    case reportOnly = "report"

    var id: String { rawValue }
}

@MainActor
@Observable
final class GradientViewModel {
    /// Held directly so this VM can read channel state itself — see
    /// `FilterViewModel.store` for the rationale (RecordingStore direct-injection pass).
    let store: RecordingStore

    /// Connects recording state and seeds method/backend choices from supplied or global defaults.
    init(store: RecordingStore, defaults: ProcessingDefaults? = nil) {
        self.store = store
        let defaults = defaults ?? .shared
        // Seed from the global preferences so a newly-opened recording starts on
        // the user's preferred family and method, and on the backend they chose
        // once rather than one they have to re-pick per run.
        self.method = defaults.gradientDefaultMethod
        self.lastTemplateMethod = defaults.gradientDefaultTemplateMethod
        self.lastFASTRMethod = defaults.gradientDefaultFASTRMethod
        self.computeBackend = defaults.gradientComputeBackend
    }

    /// Default donor count, in neighbouring volumes total.
    static let defaultDonorVolumes = 8

    // MARK: Results
    var correctedSignal: MFFSignalData?
    var correctedPNSSignal: MFFSignalData?

    /// What the last run actually did, in the audit-log style the export writer
    /// collects (`"<operation> result: <fields>"`).
    ///
    /// The engines produce a lot of "why" — epochs left uncorrected, donors
    /// turned away, stages that stood down, scales rejected as implausible — and
    /// none of it is recoverable from the corrected samples afterwards. It is
    /// recorded here so it reaches `log_eva_<date>_<time>.txt` in the exported
    /// package and the Details disclosure in the sheet.
    var auditLogLines: [String] = []

    /// Truth-free quality numbers for the last run, graded into the history
    /// rail's pill by `GradientRunGrade`. `nil` before a run, or when the
    /// triggers left fewer than two measurable TR epochs.
    var runMetrics: GradientRunMetrics?
    var timingProbe: GradientTimingProbe?
    private var timingProbeSource: String?

    /// Identifies timing-probe inputs by sample revision, marker code, and trim counts.
    func timingProbeKey(for signal: MFFSignalData?) -> String {
        "\(signal?.dataRevision.uuidString ?? "none")/\(trMarkerCode)/\(skipStart)/\(skipEnd)"
    }

    /// Measures timing off MainActor when its key changes, forwarding cancellation
    /// to the worker. Publishes only if the task is active and marker/trim settings
    /// still match this input signal; the caller owns recording-session lifetime.
    func updateTimingProbe(for signal: MFFSignalData?) async {
        let key = timingProbeKey(for: signal)
        guard key != timingProbeSource else { return }
        timingProbe = nil
        timingProbeSource = nil
        guard let signal else { return }
        let triggers = trimmedTRMarkers(in: signal)
        let worker = Task.detached(priority: .utility) {
            GradientTimingCheck.measure(channels: signal.data, triggers: triggers, samplingRate: signal.samplingRate)
        }
        let probe = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, timingProbeKey(for: signal) == key else { return }
        timingProbe = probe
        timingProbeSource = key
    }

    /// Assesses measured timing against the active acquisition schedule and whether
    /// the configured correction can represent fractional-sample timing.
    var timingAssessment: GradientTimingAssessment? {
        guard method.supportsSliceEpochs, let timingProbe else { return nil }
        let schedule: GradientAcquisitionSchedule?
        let fractional: Bool
        if method.isFASTR {
            schedule = effectiveAcquisitionSchedule
            fractional = upsampleFactor > 1 || synchronizationProfile == .independentClocks
                || (synchronizationProfile == .custom && alignmentEnabled && subSampleAlignment)
        } else {
            schedule = .uniform(groupsPerVolume: max(1, slicesPerVolume))
            fractional = false
        }
        return timingProbe.assess(schedule: schedule, fractionalTiming: fractional)
    }

    /// Per-epoch/per-volume coverage of the last run: what was corrected, what
    /// sat at the recording's edge, and what could not be trusted. `nil` before
    /// a run. See `GradientCoverage`.
    var coverage: GradientCoverage?

    // MARK: Run state
    var isProcessing = false
    var progress = 0.0
    /// Forwards into the shared `OperationProgressCenter` so the status area has
    /// one source to read. See `OperationProgressCenter`.
    var operationProgress: OperationProgress? {
        get { store.operationProgress.progress(for: Self.progressSource) }
        set { store.operationProgress.set(newValue, for: Self.progressSource) }
    }
    static let progressSource = "MRI"
    var statusMessage: String?
    var statusIsError = false

    // MARK: UI state
    var showsPopover = false
    var showsMethodHelp = false
    var showsDonorHelp = false
    var showsAdvanced = false
    var showsSafetyHelp = false
    var showsMotionConfig = false
    var showsRunDetails = false
    var showsAcquisitionTimingImporter = false

    // MARK: Shared parameters
    var appliesToPNS = true
    /// How many neighbouring volumes contribute to a template, in total rather
    /// than split before and after.
    ///
    /// The papers describe a count of artifacts, not a one-sided reach, and the
    /// engines agree: the FASTR family reads only the sum — every scheme is
    /// handed `requestedDonorCount` and expands outward from the target itself,
    /// so the split never had an effect — and Allen AAS uses a running section
    /// instead. Only the local-template family honoured a split, where the only
    /// thing asymmetry reliably buys is edge bias.
    private var templateDonorVolumes = GradientViewModel.defaultDonorVolumes
    private var fastrDonorEpochs = 30
    /// Default count for the selected family: FASTR epochs or ordinary template volumes.
    var defaultDonorCount: Int { method.isFASTR ? 30 : Self.defaultDonorVolumes }
    /// Routes the shared UI control to separate family-specific stored counts, preserving
    /// each family’s setting when the user switches methods.
    var donorVolumes: Int {
        get { method.isFASTR ? fastrDonorEpochs : templateDonorVolumes }
        set {
            if method.isFASTR { fastrDonorEpochs = newValue }
            else { templateDonorVolumes = newValue }
        }
    }

    /// The total split as evenly as the engines want it, remainder before.
    private var donorSplit: (before: Int, after: Int) {
        let total = max(1, donorVolumes)
        let after = total / 2
        return (total - after, after)
    }
    var trMarkerCode = "TREV"
    var method = MRIGradientMethod.allenIAR
    var slicesPerVolume = 1
    var acquisitionTimingMode = GradientAcquisitionTimingMode.wholeVolume
    var multibandFactor = 1
    var acquisitionGroupCount = 1
    var jsonAcquisitionSchedule: GradientAcquisitionSchedule?
    /// Keep imported offsets available while comparing against even spacing.
    var useJSONSliceTiming = true
    var acquisitionTimingSourceName: String?
    /// Where the trigger sits inside its artifact epoch, as a fraction.
    private var templateTriggerPosition = 0.0
    private var fastrTriggerPosition = 0.0
    /// Routes trigger position to the selected family’s stored value. It is a fraction
    /// of an artifact epoch, not seconds or a recording sample index.
    var relativeTriggerPosition: Double {
        get { method.isFASTR ? fastrTriggerPosition : templateTriggerPosition }
        set {
            if method.isFASTR { fastrTriggerPosition = newValue }
            else { templateTriggerPosition = newValue }
        }
    }
    var computeBackend = GradientComputeBackend.cpu

    // MARK: Alignment (FASTR family)
    var alignmentEnabled = false
    var subSampleAlignment = false
    var upsampleFactor = 1
    var synchronizationProfile = GradientSynchronizationProfile.custom

    // MARK: Template scaling (FASTR family)
    var templateScaling = GradientTemplateScaling.unscaled
    var templateScaleSmoothingEpochs = 15
    var templateScaleMinimum = 0.2
    var templateScaleMaximum = 5.0

    // MARK: Correlation donors (FASTR family)
    // Retained after the GE/NNU donor and fractional-alignment sweeps:
    // 30 donors, ±20 TRs, first differences; alignment stays off above.
    // Replay deliberately restores historical values when these keys are absent.
    var donorRanking = GradientDonorRanking.methodDefault
    var correlationThreshold = 0.9
    var correlationFeature: GradientCorrelationFeature = .firstDifference
    var minimumCorrelatedDonors = 30
    var correlationSearchWindow = 20

    // MARK: Event protection (opt-in, FASTR and FARM)
    var eventProtectionEnabled = false
    var eventProtectionMarkerCodes = ["Stim"]
    var eventProtectionCodeEntry = ""
    var eventProtectionStartMilliseconds = 0.0
    var eventProtectionEndMilliseconds = 800.0
    var supportsEventProtection: Bool { method == .fastr || method == .farm }
    var eventProtectionHelp: String {
        let common = "Protect the selected event codes using one shared time window. Overlapping windows are merged. Longer windows or more codes leave fewer donors and may increase residual artifact; targets with too few donors remain uncorrected. Protection controls donor selection only: alignment, fitted scaling, OBS and ANC can still affect responses."
        guard method == .farm else { return common }
        return common + " FARM uses fixed temporal donors for protected targets; outside protection, correlation selection remains response-sensitive. Tests with alignment preserved responses closely inside protected windows, but some configurations changed output elsewhere. Protection is not a guarantee of signal preservation throughout the recording."
    }

    func setEventProtectionCode(_ code: String, selected: Bool) {
        eventProtectionMarkerCodes.removeAll { $0 == code }
        if selected { eventProtectionMarkerCodes.append(code) }
    }

    func addEventProtectionCodeEntry() {
        let code = eventProtectionCodeEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        if !eventProtectionMarkerCodes.contains(code) { eventProtectionMarkerCodes.append(code) }
        eventProtectionCodeEntry = ""
    }
    var eventProtectionPreset: GradientProtectionWindowPreset {
        get {
            GradientProtectionWindowPreset.allCases.first {
                $0.milliseconds?.lowerBound == eventProtectionStartMilliseconds
                    && $0.milliseconds?.upperBound == eventProtectionEndMilliseconds
            } ?? .custom
        }
        set {
            guard let window = newValue.milliseconds else { return }
            eventProtectionStartMilliseconds = window.lowerBound
            eventProtectionEndMilliseconds = window.upperBound
        }
    }

    func eventProtectionValidationMessage(for signal: MFFSignalData?) -> String? {
        guard supportsEventProtection, eventProtectionEnabled else { return nil }
        guard eventProtectionStartMilliseconds.isFinite, eventProtectionEndMilliseconds.isFinite,
              eventProtectionStartMilliseconds < eventProtectionEndMilliseconds else {
            return "Protection start and end must be finite, with start earlier than end."
        }
        guard !eventProtectionMarkerCodes.isEmpty,
              eventProtectionMarkerCodes.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return "Select or add at least one event code to protect."
        }
        guard let signal else { return "Load a recording to select protected events." }
        let codes = Set(eventProtectionMarkerCodes)
        let missing = codes.subtracting(Set(signal.events.map(\.code))).sorted()
        guard missing.isEmpty else { return "No events for selected codes: \(missing.joined(separator: ", "))." }
        let events = signal.events.filter { codes.contains($0.code) }
        guard events.allSatisfy({ $0.beginTimeSeconds.isFinite }) else {
            return "Protected events must have finite onset times."
        }
        guard !eventProtectionIntervals(in: signal).isEmpty else {
            return "The protection windows do not overlap this recording."
        }
        return nil
    }

    /// Uses the EEG recording's event times for both EEG and PNS. Bounds are
    /// snapped outward to native samples, clipped to the data, then merged.
    private func eventProtectionIntervals(in signal: MFFSignalData) -> [Range<Double>] {
        let rate = signal.samplingRate
        guard rate.isFinite, rate > 0, let count = signal.data.first?.count, count > 0 else { return [] }
        let duration = Double(count) / rate
        let codes = Set(eventProtectionMarkerCodes)
        let windows = signal.events.filter { codes.contains($0.code) }.compactMap { event -> Range<Double>? in
            let start = max(0, min(duration, event.beginTimeSeconds + eventProtectionStartMilliseconds / 1000))
            let end = max(0, min(duration, event.beginTimeSeconds + eventProtectionEndMilliseconds / 1000))
            guard start.isFinite, end.isFinite, start < end else { return nil }
            return max(0, floor(start * rate) / rate)..<min(duration, ceil(end * rate) / rate)
        }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Double>] = []
        for window in windows {
            if let last = merged.last, window.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, window.upperBound)
            } else {
                merged.append(window)
            }
        }
        return merged
    }

    func eventProtectionPolicy(for signal: MFFSignalData) throws -> GradientDonorPolicy? {
        guard supportsEventProtection, eventProtectionEnabled else { return nil }
        if let message = eventProtectionValidationMessage(for: signal) {
            throw GradientCorrectionError.invalidConfiguration(message)
        }
        return GradientDonorPolicy(protectedIntervals: eventProtectionIntervals(in: signal),
                                   maximumDistanceSeconds: 90, minimumDonors: 4,
                                   useTemporalDonorsForProtectedTargets: true)
    }

    // MARK: OBS (FASTR family)
    var obsSelection = GradientOBSSelection.off
    var obsFixedComponents = 3
    var obsVarianceThreshold = 0.9
    var obsMaximumComponents = 5
    var obsChunkSeconds = 60.0
    var obsMaximumEpochsPerChunk = 256
    var obsResidualEnergyFloor = 0.01

    // MARK: ANC (FASTR family and Allen IAR)
    var ancEnabled = false
    var ancSliceHighPass = false
    var ancFilterLength = 32
    var ancStepSize = 0.01

    // MARK: Local template (MAS / MAR / wAAS / wAAR)

    /// Exponential weighting time constant for wAAS/wAAR, in seconds. A donor
    /// this far from the target counts for 1/e of an adjacent one.
    var localWeightingTimeConstantSeconds = 4.0
    /// Reject donors whose waveform does not resemble the target's, scored on
    /// the highest-variance channel so every channel shares one donor set.
    var localRejectsUncorrelatedDonors = false
    var localMinimumDonorCorrelation = 0.9
    var localMinimumDonorDistance = 0
    var localMinimumDonorCount = 1
    var localSkipsTargetsWithoutEnoughDonors = false

    // MARK: Allen IAR

    /// Epochs the running template spans, or 0 for the preset's own choice.
    ///
    /// The slice preset derives this from the epoch rate — roughly 7.5 seconds
    /// of epochs, which at 30 slices per 2 s TR is far more than the volume
    /// preset's 25 — so a fixed default here would silently override the method.
    /// 0 means "let the preset decide".
    var allenSectionEpochs = 0
    var allenCorrelationGate = 0.975
    var allenInitialEpochs = 5

    // MARK: Channel scope

    /// Channels that receive template subtraction but skip OBS and ANC.
    ///
    /// One user-facing concept over two engine sets. `excludedChannels` passes a
    /// channel through untouched, which is the wrong tool for a channel you still
    /// want corrected but do not trust the residual-modelling stages on — OBS
    /// pools epochs into a shared basis and ANC adapts against the artifact
    /// estimate, and a questionable channel distorts both.
    var templateOnlyChannelSetID: ChannelSet.ID?

    /// Resolved 0-based indices for `templateOnlyChannelSetID`.
    var templateOnlyChannels: Set<Int> {
        guard let id = templateOnlyChannelSetID,
              let set = ChannelSetStore.shared.allSets.first(where: { $0.id == id })
        else { return [] }
        return Set(set.channelIndices)
    }

    // MARK: Motion censoring
    var excludeHighMotion = false
    var motionParameters: MotionParameters?
    /// Set when a restored step recorded a motion file that does not match the
    /// one currently loaded — the external-input staleness rule (ROADMAP RW-1
    /// item 11). Nil means "no recorded fingerprint to compare, or it matches".
    ///
    /// Reported rather than resolved: EVA cannot fetch the file the step was run
    /// with, and correcting with a different motion series while showing the old
    /// node's parameters is the failure this exists to make visible.
    var motionSourceMismatch: String?
    var motionFileFormat = MotionFileFormat.auto
    var motionFDThreshold = 0.5
    var motionRadiusMm = 50.0
    var motionMetric = GradientMotionMetric.translationOnly

    /// Whether unreliable spans become `MRI_GRAD_UNRELIABLE` events. On by
    /// default: marking them costs nothing, and PSA decides separately whether
    /// to reject on them.
    var unreliablePolicy = GradientUnreliablePolicy.markEvents

    /// Why this configuration cannot run, when it needs a motion file and none
    /// is loaded — Moosmann always, any other method when "Exclude high-motion
    /// TRs" is on. `nil` when nothing is missing.
    ///
    /// A refusal, not a fallback (ROADMAP MRI-1, owner 2026-09-26). Without
    /// motion, Moosmann quietly became moving-average FASTR and censoring
    /// quietly censored nothing, while the step written to `eva.xml` still named
    /// the method and the switch — a run the file did not describe. Motion
    /// cannot be found automatically: the operator supplies the 1D file.
    var missingRequiredMotion: String? {
        let needsMotion = method.usesMotion || excludeHighMotion
        guard needsMotion, (motionParameters?.count ?? 0) < 2 else { return nil }
        return method.usesMotion
            ? "\(method.label) needs this recording's motion file. Load it with Configure Motion… before applying."
            : "“Exclude high-motion TRs” is on but no motion file is loaded. Load one with Configure Motion…, or turn the option off."
    }

    // MARK: TR-marker alignment
    var skipStart = 0
    var skipEnd = 0
    var trSeconds = 0.0

    /// Whether a corrected EEG output is currently available to downstream processing.
    var isActive: Bool { correctedSignal != nil }

    /// Last method chosen in each family, so switching tabs and switching back
    /// returns to what you were using rather than resetting to the first entry.
    private var lastTemplateMethod = MRIGradientMethod.allenIAR
    private var lastFASTRMethod = MRIGradientMethod.fastr

    /// What the method dropdown offers: the current family's live methods, plus
    /// the current selection when that has been retired. A replay can select a
    /// retired method, and it should stay visible and named rather than leaving
    /// the control blank.
    var selectableMethods: [MRIGradientMethod] {
        let live = method.category.methods
        return live.contains(method) ? live : live + [method]
    }

    /// Drives the family tab. Reading derives the family from the current
    /// method; writing restores that family's last selection.
    var categoryBinding: Binding<MRIGradientCategory> {
        Binding(
            get: { self.method.category },
            set: { category in
                guard category != self.method.category else { return }
                switch self.method.category {
                case .template: self.lastTemplateMethod = self.method
                case .fastr: self.lastFASTRMethod = self.method
                }
                self.method = category == .template
                    ? self.lastTemplateMethod
                    : self.lastFASTRMethod
            }
        )
    }

    /// Whether the GPU path is offered at all on this machine.
    var isMetalAvailable: Bool { GradientTemplateCorrector.isMetalAvailable }

    /// Whether the selected method's engine actually has a GPU path here.
    /// `GradientAAS` has none, so Fast AAS and Allen AAS always run on the CPU.
    var backendIsAvailable: Bool {
        switch method.engine {
        case .sliceTemplate: return GradientTemplateCorrector.isMetalAvailable
        case .localTemplate: return LocalTemplateMetalBackend.isAvailable
        case .averageTemplate: return false
        }
    }

    /// The timing schedule FASTR will actually use. Simultaneously acquired
    /// multiband slices share one group and therefore one artifact epoch.
    var effectiveAcquisitionSchedule: GradientAcquisitionSchedule? {
        switch acquisitionTimingMode {
        case .wholeVolume:
            return .uniform(groupsPerVolume: 1)
        case .slicesAndMultiband:
            guard slicesPerVolume >= 1, multibandFactor >= 1 else { return nil }
            return .uniform(
                groupsPerVolume: (slicesPerVolume + multibandFactor - 1) / multibandFactor
            )
        case .acquisitionGroupCount:
            guard acquisitionGroupCount >= 1 else { return nil }
            return .uniform(groupsPerVolume: acquisitionGroupCount)
        case .jsonSidecar:
            guard let jsonAcquisitionSchedule else { return nil }
            return useJSONSliceTiming
                ? jsonAcquisitionSchedule
                : .uniform(groupsPerVolume: jsonAcquisitionSchedule.groupsPerVolume)
        }
    }

    /// Number of distinct artifact acquisition instants per TR, or zero if timing is unresolved.
    var effectiveAcquisitionGroupCount: Int {
        effectiveAcquisitionSchedule?.groupsPerVolume ?? 0
    }

    /// Nil means the selected timing source is complete and internally valid.
    var acquisitionTimingValidationMessage: String? {
        guard method.isFASTR else { return nil }
        if acquisitionTimingMode == .slicesAndMultiband {
            if slicesPerVolume < 1 { return "Total slices must be at least 1." }
            if multibandFactor < 1 { return "Multiband factor must be at least 1." }
        }
        if acquisitionTimingMode == .acquisitionGroupCount, acquisitionGroupCount < 1 {
            return "Acquisition group count must be at least 1."
        }
        guard let schedule = effectiveAcquisitionSchedule else {
            return "Import a JSON timing sidecar before applying."
        }
        switch schedule {
        case .uniform(let count):
            return count >= 1 ? nil : "Acquisition group count must be at least 1."
        case .offsetsFractionOfTR(let offsets):
            guard !offsets.isEmpty,
                  offsets.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1 }),
                  zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else {
                return "JSON fractional offsets must be increasing values from 0 up to, but not including, 1."
            }
        case .offsetsSeconds(let offsets):
            guard !offsets.isEmpty,
                  offsets.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else {
                return "JSON offsets in seconds must be non-negative and strictly increasing."
            }
        }
        return nil
    }

    /// Applies a small, human-readable JSON timing sidecar. Explicit offsets
    /// take precedence over count metadata; supplying both offset units is an
    /// error because their relationship cannot be inferred safely.
    /// Validates candidate values before assigning model properties, so malformed JSON
    /// does not partially replace timing settings. Standard SliceTiming repeats simultaneous
    /// multiband times; those are deduplicated/sorted into acquisition groups.
    func applyAcquisitionTimingJSON(data: Data, sourceName: String) throws {
        let document = try JSONDecoder().decode(GradientAcquisitionTimingDocument.self, from: data)
        let secondsSources = [
            document.acquisitionGroupOffsetsSeconds,
            document.sliceTiming
        ].compactMap { $0 }
        if secondsSources.count > 1 ||
            (!secondsSources.isEmpty && document.acquisitionGroupOffsetsFractionOfTR != nil) {
            throw GradientCorrectionError.invalidConfiguration(
                "JSON must provide one timing array, in seconds or fractions of TR"
            )
        }

        // Decode into temporary candidates first. Assignments at the end form the
        // commit point after all timing validation succeeds.
        let candidateSlices = document.totalSlices ?? document.sliceTiming?.count ?? slicesPerVolume
        let candidateMB = document.multibandFactor
            ?? document.multibandAccelerationFactor
            ?? multibandFactor
        guard candidateSlices >= 1 else {
            throw GradientCorrectionError.invalidConfiguration("totalSlices must be at least 1")
        }
        guard candidateMB >= 1 else {
            throw GradientCorrectionError.invalidConfiguration("multibandFactor must be at least 1")
        }

        let candidateMode: GradientAcquisitionTimingMode
        let candidateJSONSchedule: GradientAcquisitionSchedule?
        var candidateGroupCount = acquisitionGroupCount
        if let rawOffsets = secondsSources.first {
            // Standard SliceTiming lists one value per anatomical slice, so
            // simultaneous multiband slices repeat an offset. FASTR needs the
            // distinct acquisition instants in chronological order.
            let offsets = document.sliceTiming != nil
                ? Array(Set(rawOffsets)).sorted()
                : rawOffsets
            guard !offsets.isEmpty,
                  offsets.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw GradientCorrectionError.invalidConfiguration(
                    "timing offsets in seconds must be finite, non-negative, and strictly increasing"
                )
            }
            candidateJSONSchedule = .offsetsSeconds(offsets)
            candidateMode = .jsonSidecar
        } else if let offsets = document.acquisitionGroupOffsetsFractionOfTR {
            guard !offsets.isEmpty,
                  offsets.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1 }),
                  zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw GradientCorrectionError.invalidConfiguration(
                    "fractional timing offsets must be finite, strictly increasing, and in [0, 1)"
                )
            }
            candidateJSONSchedule = .offsetsFractionOfTR(offsets)
            candidateMode = .jsonSidecar
        } else if let count = document.acquisitionGroupCount {
            guard count >= 1 else {
                throw GradientCorrectionError.invalidConfiguration("acquisitionGroupCount must be at least 1")
            }
            candidateGroupCount = count
            candidateJSONSchedule = jsonAcquisitionSchedule
            candidateMode = .acquisitionGroupCount
        } else if document.totalSlices != nil || document.multibandFactor != nil
                    || document.multibandAccelerationFactor != nil {
            candidateJSONSchedule = jsonAcquisitionSchedule
            candidateMode = .slicesAndMultiband
        } else {
            throw GradientCorrectionError.invalidConfiguration(
                "JSON contains no recognized acquisition timing fields"
            )
        }

        slicesPerVolume = candidateSlices
        multibandFactor = candidateMB
        acquisitionGroupCount = candidateGroupCount
        jsonAcquisitionSchedule = candidateJSONSchedule
        acquisitionTimingMode = candidateMode
        if candidateMode == .jsonSidecar { useJSONSliceTiming = true }
        acquisitionTimingSourceName = sourceName
    }

    /// Reads the file-import result under temporary security-scoped access, applies its
    /// timing metadata, and reports decoding/validation failures in model status.
    /// The defer releases file access even if reading or decoding throws.
    func handleAcquisitionTimingImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            try applyAcquisitionTimingJSON(
                data: Data(contentsOf: url),
                sourceName: url.lastPathComponent
            )
            statusMessage = "Loaded acquisition timing from \(url.lastPathComponent)."
            statusIsError = false
        } catch {
            statusMessage = "Could not load acquisition timing: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    /// Clears corrected outputs, audit lines, quality metrics, and coverage.
    /// Processing flags, progress, and configuration are managed by the caller.
    func clearResults() {
        correctedSignal = nil
        correctedPNSSignal = nil
        auditLogLines = []
        runMetrics = nil
        coverage = nil
    }

    /// Clears recording results, progress, timing probes, and open-panel state.
    /// Processing parameters and loaded motion data are not comprehensively reset here.
    func resetForClose() {
        timingProbe = nil
        timingProbeSource = nil
        correctedSignal = nil
        correctedPNSSignal = nil
        auditLogLines = []
        runMetrics = nil
        coverage = nil
        isProcessing = false
        progress = 0
        operationProgress = nil
        statusMessage = nil
        statusIsError = false
        showsPopover = false
        showsMethodHelp = false
        showsDonorHelp = false
        showsAdvanced = false
        showsSafetyHelp = false
        showsMotionConfig = false
        showsRunDetails = false
        templateOnlyChannelSetID = nil
    }

    /// Volume indices flagged as high-motion (FD > threshold), or empty when the
    /// user hasn't enabled exclusion / motion isn't loaded.
    func highMotionVolumeSet() -> Set<Int> {
        guard excludeHighMotion, let motion = motionParameters, motion.count >= 2 else {
            return []
        }
        // Deliberately the same definition the motion-informed scheme uses
        // internally, rather than `MotionParameters.volumesExceeding`. That
        // helper is fixed to all six rigid-body terms, so it ignored the metric
        // picker: a user who chose Translation Only still got a set computed
        // from all six, and every method except Moosmann silently excluded
        // different volumes than the sheet said it would. One definition now.
        return GradientDonorSelection.highMotionVolumes(
            motion: motion.samples,
            metric: motionMetric,
            thresholdMm: motionFDThreshold,
            radiusMm: motionRadiusMm
        )
    }

    // MARK: - Engine configuration

    /// Config for the FASTR family.
    /// Snapshots FASTR settings into engine configuration, translating UI choices
    /// into alignment, donor, OBS, ANC, and channel-exclusion policies and clamping limits.
    private func sliceTemplateConfig() -> GradientCorrectionConfig {
        var config = GradientCorrectionConfig()
        let acquisitionSchedule = effectiveAcquisitionSchedule
            ?? .uniform(groupsPerVolume: 1)
        config.acquisitionSchedule = acquisitionSchedule
        config.numberOfSlices = max(1, acquisitionSchedule.groupsPerVolume)
        config.relativeTriggerPosition = min(max(relativeTriggerPosition, 0), 1)
        // Summed straight back into `requestedDonorCount`, which is all the
        // FASTR family ever reads.
        config.averagingWindowBefore = donorSplit.before
        config.averagingWindowAfter = donorSplit.after
        config.upsampleFactor = max(1, upsampleFactor)

        switch synchronizationProfile {
        case .scannerSlaved:
            config.alignmentEnabled = true
            config.subSampleAlignment = false
            config.alignmentSearchRadius = 1
        case .independentClocks:
            config.alignmentEnabled = true
            config.subSampleAlignment = true
            config.alignmentSearchRadius = nil
        case .custom:
            config.alignmentEnabled = alignmentEnabled
            config.subSampleAlignment = alignmentEnabled && subSampleAlignment
            config.alignmentSearchRadius = nil
        }

        config.templateScaling = templateScaling
        config.templateScaleSmoothingEpochs = max(1, templateScaleSmoothingEpochs)
        let lower = max(0.001, min(templateScaleMinimum, templateScaleMaximum))
        let upper = max(lower, templateScaleMaximum)
        config.templateScaleRange = lower...upper

        switch method {
        case .moosmann:
            config.templateScheme = .motionInformed
            config.motion = motionParameters?.samples
            config.motionThresholdMm = motionFDThreshold
            config.motionMetric = motionMetric
            config.motionRadiusMm = motionRadiusMm
        case .farm:
            config.templateScheme = .correlationRanked
        default:
            config.templateScheme = .temporalNeighbors
        }
        // Squared-correlation ranking replaces whatever the method would have
        // used, which is what the historical BERGEN option did.
        if donorRanking == .squaredCorrelation {
            config.templateScheme = .squaredCorrelationRanked
            config.allowsSelfDonation = true
        }
        config.correlationFeature = correlationFeature
        config.correlationThreshold = correlationThreshold
        config.minimumCorrelatedDonors = max(1, minimumCorrelatedDonors)
        config.correlationSearchWindow = max(1, correlationSearchWindow)

        switch obsSelection {
        case .off: config.obs = .off
        case .automatic: config.obs = .automatic
        case .fixed: config.obs = .fixed(componentCount: max(1, obsFixedComponents))
        }
        config.obsVarianceThreshold = obsVarianceThreshold
        config.obsMaximumComponents = max(1, obsMaximumComponents)
        config.obsChunkSeconds = max(1, obsChunkSeconds)
        config.obsMaximumEpochsPerChunk = max(GradientOBS.minimumEpochsForBasis, obsMaximumEpochsPerChunk)
        config.obsResidualEnergyFloor = max(0, obsResidualEnergyFloor)

        config.anc = ancEnabled
        config.ancHighPass = ancSliceHighPass ? .sliceTriggerDependent : .fixed2Hz
        config.ancFilterLength = max(1, ancFilterLength)
        config.ancStepSize = ancStepSize

        // Moosmann censors intrinsically; the explicit set applies elsewhere.
        if method != .moosmann {
            config.censoredVolumes = highMotionVolumeSet()
        }
        let templateOnly = templateOnlyChannels
        config.obsExcludedChannels = templateOnly
        config.ancExcludedChannels = templateOnly

        config.computeBackend = computeBackend
        return config
    }

    /// Config for the AAS family.
    /// Starts from the selected Allen/local AAS preset, then applies timing, donor,
    /// ANC, and motion-censor settings at this signal’s sampling rate.
    private func averageTemplateConfig(samplingRate: Double) -> GradientAAS.Config {
        var config: GradientAAS.Config
        switch method {
        case .allenIAR:
            config = slicesPerVolume > 1
                ? .allenIARSlice(
                    slicesPerVolume: slicesPerVolume,
                    samplingRate: samplingRate,
                    trSeconds: trSeconds > 0 ? trSeconds : nil
                )
                : .allenIARVolume
            if allenSectionEpochs > 0 {
                config.templateWindow = .fixedSections(epochCount: max(2, allenSectionEpochs))
            }
            config.correlationGate = allenCorrelationGate
            config.alwaysIncludeInitialEpochs = max(0, allenInitialEpochs)
        default:
            config = .evaLocal
            config.templateWindow = .localNeighbors(
                before: donorSplit.before,
                after: donorSplit.after
            )
        }
        config.relativeTriggerPosition = min(max(relativeTriggerPosition, 0), 1)
        config.anc = ancEnabled
        config.ancHighPass = ancSliceHighPass ? .sliceTriggerDependent : .fixed2Hz
        config.ancFilterLength = max(1, ancFilterLength)
        config.ancStepSize = ancStepSize
        config.censoredVolumes = highMotionVolumeSet()
        return config
    }

    /// Config for the AMRI-style local template family.
    /// Builds local-template settings, converting distance-weighting seconds to samples
    /// and choosing median/weighted reduction, scale fitting, and insufficient-donor behavior.
    private func localTemplateConfig(samplingRate: Double) -> LocalTemplateConfiguration {
        var config = LocalTemplateConfiguration()
        config.donorsBefore = donorSplit.before
        config.donorsAfter = donorSplit.after
        config.reducer = method.weightsDonorsByDistance
            ? .exponentiallyWeighted(
                timeConstantSamples: max(1, localWeightingTimeConstantSeconds * samplingRate)
            )
            : .median
        config.fit = method.fitsTemplateScale ? .leastSquares : .unscaled
        config.minimumDonorDistanceSamples = max(0, localMinimumDonorDistance)
        config.minimumDonorCount = max(1, localMinimumDonorCount)
        config.insufficientDonorPolicy = localSkipsTargetsWithoutEnoughDonors
            ? .skipTarget
            : .useAvailable
        config.minimumDonorCorrelation = localRejectsUncorrelatedDonors
            ? localMinimumDonorCorrelation
            : nil
        config.computeBackend = computeBackend
        config.excludedDonorIndices = highMotionVolumeSet()
        return config
    }

    // MARK: - eva.xml bridge

    /// Marks the parameter block as belonging to the clean-room engines.
    private static let engineToken = "cleanroom-1"

    /// Keys that only EVA's previous gradient correctors ever wrote.
    ///
    /// Absence of the engine token is *not* enough to call a block legacy — a
    /// hand-written processing script that says nothing but `method` and
    /// `trMarkerCode` is perfectly valid and must still run. What identifies an
    /// old block is a key that no current engine has.
    private static let legacyOnlyKeys = [
        "facetWindow", "obsRandomSampling", "bergenRSquareDonors",
        "fastrDonorSelection", "moosmannMotionMetric", "metal"
    ]

    /// Whether this block came from a corrector whose options no longer map.
    private static func isLegacy(_ p: [String: String]) -> Bool {
        guard p["engine"] != engineToken else { return false }
        if legacyOnlyKeys.contains(where: { p[$0] != nil }) { return true }
        // `obs` changed from a bool to a three-way selection, so a bool here is
        // itself evidence of the old writer.
        if let obs = p["obs"], obs == "true" || obs == "false" { return true }
        return false
    }

    /// Serializes settings relevant to the selected engine for processing history/replay.
    /// Includes acquisition offsets and motion fingerprint metadata, not the motion samples
    /// themselves. UI visibility, progress, and corrected sample buffers are omitted.
    var parameters: [String: String] {
        var params: [String: String] = [
            "engine": Self.engineToken,
            "method": method.rawValue,
            "trMarkerCode": trMarkerCode,
            "donorVolumes": "\(donorVolumes)",
            "backend": computeBackend.rawValue
        ]
        if method.supportsSliceEpochs {
            params["slices"] = "\(slicesPerVolume)"
            params["relativeTriggerPosition"] = "\(relativeTriggerPosition)"
        }
        if method.isFASTR {
            params["acquisitionTimingMode"] = acquisitionTimingMode.rawValue
            if acquisitionTimingMode == .jsonSidecar {
                params["useJSONSliceTiming"] = "\(useJSONSliceTiming)"
            }
            params["multibandFactor"] = "\(multibandFactor)"
            params["acquisitionGroupCount"] = "\(acquisitionGroupCount)"
            if acquisitionTimingMode == .jsonSidecar, let jsonAcquisitionSchedule {
                switch jsonAcquisitionSchedule {
                case .uniform(let count):
                    params["acquisitionOffsetsUnit"] = "uniform"
                    params["acquisitionOffsets"] = "\(count)"
                case .offsetsFractionOfTR(let offsets):
                    params["acquisitionOffsetsUnit"] = "fractionOfTR"
                    params["acquisitionOffsets"] = offsets.map { String(format: "%.9g", $0) }.joined(separator: ",")
                case .offsetsSeconds(let offsets):
                    params["acquisitionOffsetsUnit"] = "seconds"
                    params["acquisitionOffsets"] = offsets.map { String(format: "%.9g", $0) }.joined(separator: ",")
                }
            }
            if let acquisitionTimingSourceName {
                params["acquisitionTimingSource"] = acquisitionTimingSourceName
            }
            params["upsampleFactor"] = "\(upsampleFactor)"
            params["synchronizationProfile"] = synchronizationProfile.rawValue
            switch synchronizationProfile {
            case .scannerSlaved:
                params["alignment"] = "true"
                params["subSample"] = "false"
            case .independentClocks:
                params["alignment"] = "true"
                params["subSample"] = "true"
            case .custom:
                params["alignment"] = "\(alignmentEnabled)"
                params["subSample"] = "\(subSampleAlignment)"
            }
            params["templateScaling"] = templateScaling.rawValue
            params["scaleSmoothingEpochs"] = "\(templateScaleSmoothingEpochs)"
            params["scaleMinimum"] = String(format: "%.4f", templateScaleMinimum)
            params["scaleMaximum"] = String(format: "%.4f", templateScaleMaximum)
            params["donorRanking"] = donorRanking.rawValue
            params["correlationFeature"] = correlationFeature.rawValue
            params["correlationThreshold"] = String(format: "%.4f", correlationThreshold)
            params["minimumCorrelatedDonors"] = "\(minimumCorrelatedDonors)"
            params["correlationSearchWindow"] = "\(correlationSearchWindow)"
            if supportsEventProtection {
                params["eventProtectionEnabled"] = "\(eventProtectionEnabled)"
                // JSON preserves codes containing commas, quotes or spaces.
                params["eventProtectionMarkerCodes"] = String(
                    decoding: (try? JSONEncoder().encode(eventProtectionMarkerCodes)) ?? Data("[]".utf8),
                    as: UTF8.self)
                params["eventProtectionStartMilliseconds"] = String(eventProtectionStartMilliseconds)
                params["eventProtectionEndMilliseconds"] = String(eventProtectionEndMilliseconds)
            }
            params["obs"] = obsSelection.rawValue
            params["obsFixedComponents"] = "\(obsFixedComponents)"
            params["obsVarianceThreshold"] = String(format: "%.4f", obsVarianceThreshold)
            params["obsMaximumComponents"] = "\(obsMaximumComponents)"
            params["obsChunkSeconds"] = String(format: "%.2f", obsChunkSeconds)
            params["obsMaximumEpochsPerChunk"] = "\(obsMaximumEpochsPerChunk)"
            params["obsResidualEnergyFloor"] = String(format: "%.5f", obsResidualEnergyFloor)
        }
        if method == .allenIAR {
            params["allenSectionEpochs"] = "\(allenSectionEpochs)"
            params["allenCorrelationGate"] = String(format: "%.4f", allenCorrelationGate)
            params["allenInitialEpochs"] = "\(allenInitialEpochs)"
        }
        if method.engine == .localTemplate {
            params["localMinimumDonorDistance"] = "\(localMinimumDonorDistance)"
            params["localMinimumDonorCount"] = "\(localMinimumDonorCount)"
            params["localSkipsTargets"] = "\(localSkipsTargetsWithoutEnoughDonors)"
            if method.weightsDonorsByDistance {
                params["localWeightingTimeConstant"] = String(format: "%.3f", localWeightingTimeConstantSeconds)
            }
            params["localRejectsUncorrelatedDonors"] = "\(localRejectsUncorrelatedDonors)"
            if localRejectsUncorrelatedDonors {
                params["localMinimumDonorCorrelation"] = String(format: "%.4f", localMinimumDonorCorrelation)
            }
        }
        if let id = templateOnlyChannelSetID, method.isFASTR {
            params["templateOnlyChannelSetID"] = id.uuidString
        }
        if method.isFASTR || method == .allenIAR {
            params["anc"] = "\(ancEnabled)"
            params["ancSliceHighPass"] = "\(ancSliceHighPass)"
            params["ancFilterLength"] = "\(ancFilterLength)"
            params["ancStepSize"] = String(format: "%.5f", ancStepSize)
        }
        if method.usesMotion || excludeHighMotion {
            params["motionFDThreshold"] = String(format: "%.2f", motionFDThreshold)
            params["motionMetric"] = motionMetric.rawValue
            params["motionRadiusMm"] = String(format: "%.1f", motionRadiusMm)
            // Which motion file, at what size and date, with how many rows after
            // trimming. Without it, two runs that censored different volumes
            // recorded the same parameters and hashed to the same history node.
            if let fingerprint = motionParameters?.currentFingerprint {
                params.merge(fingerprint.parameterValues) { current, _ in current }
            }
        }
        // Four inputs the correction reads but this block used to omit — found by
        // the REWIND determinism audit (2026-08-13). `skipStart`/`skipEnd` trim
        // the TR-marker list in `trimmedTRMarkers`, so they change which volumes
        // are corrected at all; `appliesToPNS` decides whether the PNS channels
        // are corrected; `excludeHighMotion` gates `highMotionVolumeSet()`.
        // Motion censoring already serialized its *threshold* while omitting the
        // switch that turns it on, which is the more confusing half to lose.
        params["skipStart"] = "\(skipStart)"
        params["skipEnd"] = "\(skipEnd)"
        params["appliesToPNS"] = "\(appliesToPNS)"
        params["excludeHighMotion"] = "\(excludeHighMotion)"
        params["unreliableEvents"] = unreliablePolicy.rawValue
        return params
    }

    /// Deserialization inverse of `parameters` for Copy Processing / replay.
    ///
    /// Many missing keys leave current values untouched; compatibility defaults
    /// are explicit below. Motion samples are recording-specific and must be
    /// loaded separately when the chosen method or censoring requires them.
    ///
    /// A block written by EVA's previous gradient correctors is ignored in full.
    /// Those engines had different defaults and options that do not map onto
    /// these one-to-one — quietly applying the half that happens to share a name
    /// would produce a run the file does not describe. A block that is merely
    /// sparse, such as a hand-written processing script, is applied normally.
    /// Restores recognized portable values and checks the loaded motion fingerprint.
    /// Some absent keys deliberately restore historical defaults; this is not a reset
    /// of the entire model. The later run validation refuses required missing motion.
    func apply(parameters p: [String: String]) {
        guard !Self.isLegacy(p) else {
            statusMessage = "This file's gradient settings were written by an earlier correction engine and could not be carried over; the current defaults are in use."
            statusIsError = false
            return
        }

        if let m = p["method"].flatMap(MRIGradientMethod.init(rawValue:)) { method = m }
        if let c = p["trMarkerCode"] { trMarkerCode = c }
        // Older runs did not persist this control and used the former zero default.
        if method.supportsSliceEpochs {
            relativeTriggerPosition = p["relativeTriggerPosition"].flatMap(Double.init) ?? 0
        }
        if let v = p["donorVolumes"].flatMap(Int.init) {
            donorVolumes = v
        } else if let before = p["windowBefore"].flatMap(Int.init),
                  let after = p["windowAfter"].flatMap(Int.init) {
            // A block from before the split was retired. The sum is what every
            // engine but the local-template one was using anyway.
            donorVolumes = max(1, before + after)
        }
        if let v = p["backend"].flatMap(GradientComputeBackend.init(rawValue:)) { computeBackend = v }
        if let v = p["slices"].flatMap(Int.init) { slicesPerVolume = v }

        if let v = p["acquisitionTimingMode"].flatMap(GradientAcquisitionTimingMode.init(rawValue:)) {
            acquisitionTimingMode = v
        } else {
            // Legacy runs derived epochs from their stored slice count.
            acquisitionTimingMode = .slicesAndMultiband
        }
        // Older JSON runs always used their imported offsets. Reset explicitly
        // so replaying one after an even-spacing run cannot inherit its override.
        useJSONSliceTiming = p["useJSONSliceTiming"] != "false"
        if let v = p["multibandFactor"].flatMap(Int.init) { multibandFactor = v }
        if let v = p["acquisitionGroupCount"].flatMap(Int.init) { acquisitionGroupCount = v }
        if let unit = p["acquisitionOffsetsUnit"], let encoded = p["acquisitionOffsets"] {
            let values = encoded.split(separator: ",").compactMap { Double($0) }
            switch unit {
            case "uniform":
                if let count = values.first.map(Int.init), count >= 1 {
                    jsonAcquisitionSchedule = .uniform(groupsPerVolume: count)
                }
            case "fractionOfTR":
                jsonAcquisitionSchedule = .offsetsFractionOfTR(values)
            case "seconds":
                jsonAcquisitionSchedule = .offsetsSeconds(values)
            default:
                break
            }
        }
        if let v = p["acquisitionTimingSource"] { acquisitionTimingSourceName = v }

        if let v = p["upsampleFactor"].flatMap(Int.init) { upsampleFactor = v }
        if let v = p["synchronizationProfile"].flatMap(GradientSynchronizationProfile.init(rawValue:)) {
            synchronizationProfile = v
        } else if p["alignment"] != nil || p["subSample"] != nil {
            // Preserve runs written before synchronization profiles existed:
            // their explicit booleans described custom alignment behaviour.
            synchronizationProfile = .custom
        }
        if let v = p["alignment"] { alignmentEnabled = (v == "true") }
        if let v = p["subSample"] { subSampleAlignment = (v == "true") }
        if let v = p["templateScaling"].flatMap(GradientTemplateScaling.init(rawValue:)) {
            templateScaling = v
        }
        if let v = p["scaleSmoothingEpochs"].flatMap(Int.init) { templateScaleSmoothingEpochs = v }
        if let v = p["scaleMinimum"].flatMap(Double.init) { templateScaleMinimum = v }
        if let v = p["scaleMaximum"].flatMap(Double.init) { templateScaleMaximum = v }
        if let v = p["donorRanking"].flatMap(GradientDonorRanking.init(rawValue:)) { donorRanking = v }
        if let v = p["correlationThreshold"].flatMap(Double.init) { correlationThreshold = v }
        correlationFeature = p["correlationFeature"].flatMap(GradientCorrelationFeature.init(rawValue:)) ?? .rawWaveform
        minimumCorrelatedDonors = p["minimumCorrelatedDonors"].flatMap(Int.init) ?? 4
        correlationSearchWindow = p["correlationSearchWindow"].flatMap(Int.init) ?? 240
        // A historical step must never inherit protection from a previous run.
        eventProtectionEnabled = p["eventProtectionEnabled"] == "true"
        if let encoded = p["eventProtectionMarkerCodes"] {
            // A malformed list must fail validation, not silently protect a different code.
            eventProtectionMarkerCodes = (try? JSONDecoder().decode([String].self, from: Data(encoded.utf8))) ?? []
        } else {
            eventProtectionMarkerCodes = [p["eventProtectionMarkerCode"] ?? "Stim"]
        }
        eventProtectionCodeEntry = ""
        eventProtectionStartMilliseconds = p["eventProtectionStartMilliseconds"].flatMap(Double.init) ?? 0
        eventProtectionEndMilliseconds = p["eventProtectionEndMilliseconds"].flatMap(Double.init) ?? 800

        if let v = p["obs"].flatMap(GradientOBSSelection.init(rawValue:)) { obsSelection = v }
        if let v = p["obsFixedComponents"].flatMap(Int.init) { obsFixedComponents = v }
        if let v = p["obsVarianceThreshold"].flatMap(Double.init) { obsVarianceThreshold = v }
        if let v = p["obsMaximumComponents"].flatMap(Int.init) { obsMaximumComponents = v }
        if let v = p["obsChunkSeconds"].flatMap(Double.init) { obsChunkSeconds = v }
        if let v = p["obsMaximumEpochsPerChunk"].flatMap(Int.init) { obsMaximumEpochsPerChunk = v }
        if let v = p["obsResidualEnergyFloor"].flatMap(Double.init) { obsResidualEnergyFloor = v }

        if let v = p["allenSectionEpochs"].flatMap(Int.init) { allenSectionEpochs = v }
        if let v = p["allenCorrelationGate"].flatMap(Double.init) { allenCorrelationGate = v }
        if let v = p["allenInitialEpochs"].flatMap(Int.init) { allenInitialEpochs = v }

        if let v = p["localMinimumDonorDistance"].flatMap(Int.init) { localMinimumDonorDistance = v }
        if let v = p["localMinimumDonorCount"].flatMap(Int.init) { localMinimumDonorCount = v }
        if let v = p["localSkipsTargets"] { localSkipsTargetsWithoutEnoughDonors = (v == "true") }
        if let v = p["localWeightingTimeConstant"].flatMap(Double.init) {
            localWeightingTimeConstantSeconds = v
        }
        if let v = p["localRejectsUncorrelatedDonors"] { localRejectsUncorrelatedDonors = (v == "true") }
        if let v = p["localMinimumDonorCorrelation"].flatMap(Double.init) {
            localMinimumDonorCorrelation = v
        }

        if let v = p["anc"] { ancEnabled = (v == "true") }
        if let v = p["ancSliceHighPass"] { ancSliceHighPass = (v == "true") }
        if let v = p["ancFilterLength"].flatMap(Int.init) { ancFilterLength = v }
        if let v = p["ancStepSize"].flatMap(Double.init) { ancStepSize = v }

        if let v = p["templateOnlyChannelSetID"].flatMap(UUID.init(uuidString:)) {
            templateOnlyChannelSetID = v
        }
        if let v = p["motionMetric"].flatMap(GradientMotionMetric.init(rawValue:)) { motionMetric = v }
        if let v = p["motionRadiusMm"].flatMap(Double.init) { motionRadiusMm = v }
        if let v = p["motionFDThreshold"].flatMap(Double.init) {
            motionFDThreshold = v
            // Legacy inference: scripts written before `excludeHighMotion` was
            // serialized only emitted a threshold when censoring was on (or the
            // method needed motion anyway), so a present threshold implied it.
            // The explicit key below overrides this when it exists.
            excludeHighMotion = true
        }
        motionSourceMismatch = motionSourceMismatch(restoring: p)
        if let v = p["skipStart"].flatMap(Int.init) { skipStart = v }
        if let v = p["skipEnd"].flatMap(Int.init) { skipEnd = v }
        if let v = p["appliesToPNS"] { appliesToPNS = (v == "true") }
        if let v = p["excludeHighMotion"] { excludeHighMotion = (v == "true") }
        if let v = p["unreliableEvents"].flatMap(GradientUnreliablePolicy.init(rawValue:)) {
            unreliablePolicy = v
        }
    }

    // MARK: - Apply (the transform itself)

    /// Runs the configured method against `signal` (and `pnsSignal`, if
    /// `appliesToPNS`), updating `correctedSignal`/`correctedPNSSignal`.
    ///
    /// `onApplied` carries cross-domain invalidation (ICA/filter outputs computed
    /// on the old base are now stale) back to the caller — this store stays
    /// focused on its own domain, same pattern as
    /// `FilterViewModel.apply(to:pnsInput:onApplied:)`.
    ///
    /// This method has cancellation checks but no recording-session identity check.
    /// It publishes into this model before returning, so its owner must manage
    /// cancellation/lifetime when reusing the model across recording sessions.
    func apply(
        to signal: MFFSignalData,
        pnsSignal: MFFSignalData?,
        onApplied: @escaping () -> Void = {}
    ) async {
        await runCorrection(from: signal, pnsSignal: pnsSignal, onApplied: onApplied)
    }

    /// TR marker samples for `signal`, filtered to `trMarkerCode` and trimmed
    /// by `skipStart`/`skipEnd`.
    /// Converts marker times to sorted sample indices at the requested rate, then
    /// drops leading/trailing markers. Nonnegative trim counts are expected; too few
    /// markers for those trims returns an empty list.
    private func trimmedTRMarkers(in signal: MFFSignalData, samplingRate: Double? = nil) -> [Int] {
        let rate = samplingRate ?? signal.samplingRate
        let all = signal.events
            .filter { $0.code == trMarkerCode }
            .map { Int(($0.beginTimeSeconds * rate).rounded()) }
            .sorted()
        guard all.count > skipStart + skipEnd else { return [] }
        return Array(all[skipStart..<(all.count - skipEnd)])
    }

    /// One correction run, shared by all three engines.
    ///
    /// The engines differ only in the closure that turns channels into corrected
    /// channels; everything around it — progress staging, cancellation, PNS
    /// handling, and cross-domain invalidation — is identical, so it lives here
    /// once rather than being duplicated per family.
    /// Validates timing/motion/acquisition gaps, runs EEG and optional PNS correction
    /// in a detached worker, and publishes outputs, coverage, metrics, and audit lines.
    /// Cancellation is forwarded to the worker; errors become status without replacing
    /// existing outputs. onApplied runs after successful output publication.
    private func runCorrection(
        from signal: MFFSignalData,
        pnsSignal: MFFSignalData?,
        onApplied: @escaping () -> Void
    ) async {
        let donorPolicy: GradientDonorPolicy?
        do {
            donorPolicy = try eventProtectionPolicy(for: signal)
        } catch {
            statusMessage = error.localizedDescription
            statusIsError = true
            return
        }
        if let acquisitionTimingValidationMessage {
            statusMessage = acquisitionTimingValidationMessage
            statusIsError = true
            return
        }
        if let missingRequiredMotion {
            statusMessage = missingRequiredMotion
            statusIsError = true
            return
        }
        let trSamples = trimmedTRMarkers(in: signal)
        if let first = trSamples.first, let last = trSamples.last {
            let spacings = zip(trSamples.dropFirst(), trSamples).map { $0 - $1 }.sorted()
            let period = spacings.isEmpty ? 0 : spacings[spacings.count / 2]
            let support = max(0, first - period)..<min(signal.data[0].count, last + period)
            if signal.acquisitionSkipRanges.contains(where: { $0.overlaps(support) }) {
                statusMessage = "MRI correction spans an acquisition gap. Process uninterrupted recording intervals separately."
                statusIsError = true
                return
            }
        }
        let allTRCount = signal.events.filter { $0.code == trMarkerCode }.count
        let pnsInput = appliesToPNS ? pnsSignal : nil
        // PNS may have a different sample rate. Use the same EEG event times but
        // convert them onto the PNS sample axis rather than reusing EEG indices.
        let pnsTRSamples = pnsInput.map {
            trimmedTRMarkers(in: signal, samplingRate: $0.samplingRate)
        } ?? []
        let hasPNS = pnsInput != nil

        isProcessing = true
        progress = 0.02
        statusMessage = nil

        let usesGPU = computeBackend == .metal && backendIsAvailable
        beginOperationProgress(
            subtitle: "\(method.label) · \(usesGPU ? "Metal GPU" : "CPU")",
            hasPNS: hasPNS,
            phase: "Preparing triggers and artifact alignment"
        )
        let eegChannelCount = signal.data.count
        let pnsChannelCount = pnsInput?.data.count ?? 0
        let correctionPhase = correctionPhaseDescription()
        let (progressContinuation, progressTask) = ProgressBridge.make { [weak self] fraction in
            self?.updateCorrectionProgress(
                fraction,
                hasPNS: hasPNS,
                eegChannels: eegChannelCount,
                pnsChannels: pnsChannelCount,
                phase: correctionPhase
            )
        }

        let run = correctionClosure(samplingRate: signal.samplingRate, donorPolicy: donorPolicy)
        let pnsRun = pnsInput.map { correctionClosure(samplingRate: $0.samplingRate, donorPolicy: donorPolicy) }
        // Capture parameters before the await; reopening/editing the popover
        // during a run must not relabel that run's timing assessment.
        let timingSchedule: GradientAcquisitionSchedule? = method.supportsSliceEpochs
            ? (method.isFASTR ? effectiveAcquisitionSchedule : .uniform(groupsPerVolume: max(1, slicesPerVolume))) : nil
        let fractionalTiming = method.isFASTR && (upsampleFactor > 1 || synchronizationProfile == .independentClocks
            || (synchronizationProfile == .custom && alignmentEnabled && subSampleAlignment))

        do {
            let sourceData = signal.data
            let sourceRate = signal.samplingRate
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let corrected = try run(sourceData, trSamples) { fraction in
                    progressContinuation.yield(hasPNS ? 0.70 * fraction : fraction)
                }
                try Task.checkCancellation()
                let correctedPNSData: [[Float]]?
                if let pnsInput, let pnsRun {
                    // Only the EEG report is kept: the PNS pass repeats the same
                    // decisions on a handful of channels and would just double
                    // every line.
                    correctedPNSData = try pnsRun(pnsInput.data, pnsTRSamples) { fraction in
                        progressContinuation.yield(0.70 + 0.30 * fraction)
                    }.channels
                } else {
                    correctedPNSData = nil
                }
                try Task.checkCancellation()
                var metrics = GradientRunMetricsCalculator.measure(
                    input: sourceData,
                    output: corrected.channels,
                    triggers: trSamples,
                    samplingRate: sourceRate,
                    correctedEpochs: corrected.correctedEpochs,
                    totalEpochs: corrected.totalEpochs
                )
                if let timingSchedule, timingSchedule.groupsPerVolume > 1 {
                    metrics?.timingAssessment = GradientTimingCheck.measure(channels: sourceData,
                        triggers: trSamples, samplingRate: sourceRate)?.assess(schedule: timingSchedule, fractionalTiming: fractionalTiming)
                }
                return (corrected.channels, correctedPNSData, corrected.report, metrics, corrected.coverage)
            }
            // Detached tasks do not inherit cancellation automatically. The handler
            // explicitly cancels the worker and closes its progress stream.
            let result = try await withTaskCancellationHandler(
                operation: { try await worker.value },
                onCancel: {
                    worker.cancel()
                    progressContinuation.finish()
                }
            )
            progressContinuation.finish()
            progressTask.cancel()
            guard !Task.isCancelled else {
                isProcessing = false
                operationProgress = nil
                return
            }

            updateFinalizingProgress()

            auditLogLines = result.2
            var coverage = result.4
            coverage.addMissingTriggerGaps(triggers: trSamples, sampleCount: signal.data.first?.count ?? 0)
            if allTRCount > skipStart + skipEnd {
                coverage.trimmedLeadingVolumes = skipStart
                coverage.trimmedTrailingVolumes = skipEnd
            }
            self.coverage = coverage
            var metrics = result.3
            metrics?.edgeEpochs = coverage.epochCount(.edge)
            metrics?.unreliableEpochs = coverage.epochs.filter(\.status.isUnreliable).count
            metrics?.coverageNotes = coverage.runNotes.isEmpty ? nil : coverage.runNotes
            runMetrics = metrics
            if let timing = metrics?.timingAssessment {
                auditLogLines.append("\(Self.operation) timing: \(timing.detail)")
            }
            auditLogLines.append(contentsOf: coverage.auditLogLines(
                operation: Self.operation, samplingRate: signal.samplingRate))
            if let metrics = result.3 {
                auditLogLines.append(
                    "\(Self.operation) quality: residualP90="
                    + String(format: "%.4f", metrics.residualFractionP90)
                    + ", residualMedian=" + String(format: "%.4f", metrics.residualFractionMedian)
                    + (metrics.inBandResidualFractionP90.map { ", inBandResidualP90=" + String(format: "%.4f", $0) } ?? "")
                    + ", removedVariance=" + String(format: "%.4f", metrics.removedVarianceFraction)
                    + ", correctedEpochs=\(metrics.correctedEpochs)/\(metrics.totalEpochs)"
                )
            }
            // Which motion file this correction actually ran with, and — if the
            // parameters were restored from a step that named a different one —
            // that the two disagree. An export whose motion input silently
            // changed is the hazard; the log is where that becomes findable.
            if let fingerprint = motionParameters?.currentFingerprint,
               method.usesMotion || excludeHighMotion {
                auditLogLines.append(
                    "\(Self.operation) motionSource: \(fingerprint.name) "
                    + "(\(fingerprint.byteCount) B, \(fingerprint.rowCount) rows)"
                )
            }
            if let motionSourceMismatch {
                auditLogLines.append("\(Self.operation) motionSourceMismatch: \(motionSourceMismatch)")
            }
            let censored = highMotionVolumeSet()
            if !censored.isEmpty, !method.usesMotion {
                let listed = censored.sorted().prefix(20).map(String.init).joined(separator: ",")
                auditLogLines.append(
                    "\(Self.operation) excluded: motionCensoredVolumes=\(censored.count) "
                    + "(metric=\(motionMetric.rawValue), threshold=\(String(format: "%.2f", motionFDThreshold))mm, "
                    + "volumes \(listed)\(censored.count > 20 ? ", …" : ""))"
                )
            }
            store.cleaningVariance.record(
                CleaningVarianceAccount.between(
                    original: sourceData,
                    cleaned: result.0,
                    samplingRate: signal.samplingRate,
                    epochSeconds: CleaningVarianceAccount.defaultEpochSeconds,
                    stageName: Self.operation
                )
            )
            // Coverage becomes duration-bearing events only when requested. Replace old
            // unreliable markers instead of accumulating duplicate spans on repeated runs.
            let unreliableEvents = unreliablePolicy == .markEvents
                ? coverage.unreliableEvents(samplingRate: signal.samplingRate)
                : []
            correctedSignal = signal.replacingSamples(result.0).replacingEvents(
                GradientCoverage.replacingUnreliableEvents(in: signal.events, with: unreliableEvents)
            )
            if let pnsInput, let correctedPNSData = result.1 {
                correctedPNSSignal = pnsInput.replacingSamples(correctedPNSData, signalTypeSuffix: "MRI")
            } else {
                correctedPNSSignal = nil
            }
            statusMessage = summaryMessage(usesGPU: usesGPU, hasPNS: hasPNS)
            statusIsError = false
            progress = 1
            onApplied()
        } catch is CancellationError {
            progressContinuation.finish()
            progressTask.cancel()
        } catch {
            progressContinuation.finish()
            progressTask.cancel()
            statusMessage = error.localizedDescription
            statusIsError = true
        }
        isProcessing = false
        operationProgress = nil
    }

    /// `(channels, triggers, progress) -> corrected channels` for the selected
    /// engine. Captured before the detached task so nothing touches the main
    /// actor's state off-actor.
    /// Returns a Sendable closure with frozen engine configuration and method label.
    /// Its common tuple return adapts the three engines’ different diagnostics/coverage
    /// representations into the publication path above.
    private func correctionClosure(
        samplingRate: Double,
        donorPolicy: GradientDonorPolicy? = nil
    ) -> @Sendable ([[Float]], [Int], @escaping (Double) -> Void) throws -> (
        channels: [[Float]], report: [String], correctedEpochs: Int, totalEpochs: Int,
        coverage: GradientCoverage
    ) {
        switch method.engine {
        case .sliceTemplate:
            var config = sliceTemplateConfig()
            config.donorPolicy = donorPolicy
            let frozenConfig = config
            let label = method.label
            return { channels, triggers, progress in
                let result = try GradientTemplateCorrector.correct(
                    channels: channels,
                    volumeTriggers: triggers,
                    config: frozenConfig,
                    samplingRate: samplingRate,
                    progress: progress
                )
                return (
                    result.channels, Self.report(for: result.diagnostics, method: label),
                    result.diagnostics.correctedEpochCount, result.diagnostics.epochs.count,
                    GradientCoverage.from(
                        diagnostics: result.diagnostics,
                        sampleCount: channels.first?.count ?? 0,
                        usesMotionInformedDonors: frozenConfig.templateScheme == .motionInformed
                    )
                )
            }

        case .averageTemplate:
            let config = averageTemplateConfig(samplingRate: samplingRate)
            let label = method.label
            return { channels, triggers, progress in
                let result = try GradientAAS.correct(
                    channels: channels,
                    volumeTriggers: triggers,
                    config: config,
                    samplingRate: samplingRate,
                    progress: progress
                )
                return (
                    result.channels, Self.report(for: result.diagnostics, method: label),
                    result.diagnostics.correctedEpochCount, result.diagnostics.epochs.count,
                    GradientCoverage.from(
                        diagnostics: result.diagnostics, sampleCount: channels.first?.count ?? 0)
                )
            }

        case .localTemplate:
            let config = localTemplateConfig(samplingRate: samplingRate)
            // This engine has no progress callback of its own, so the fraction is
            // reported at the boundaries rather than faked at a finer granularity
            // than the engine actually provides.
            let label = method.label
            let floor = config.minimumDonorCorrelation
            return { channels, triggers, progress in
                progress(0)
                let result = try LocalTemplateArtifactCorrector.correctGradient(
                    channels: channels,
                    trSamples: triggers,
                    samplingRate: samplingRate,
                    configuration: config
                )
                progress(1)
                let skipped = result.eventSummaries.filter { $0.skippedReason != nil }.count
                return (
                    result.cleanedChannels,
                    Self.report(for: result.eventSummaries, method: label, correlationFloor: floor),
                    result.eventSummaries.count - skipped, result.eventSummaries.count,
                    GradientCoverage.from(
                        localSummaries: result.eventSummaries,
                        triggers: triggers,
                        sampleCount: channels.first?.count ?? 0)
                )
            }
        }
    }

    /// Chooses progress-phase text from the selected engine and optional residual stages.
    private func correctionPhaseDescription() -> String {
        switch method.engine {
        case .sliceTemplate:
            return obsSelection == .off
                ? "Building and subtracting artifact templates"
                : "Building templates and fitting OBS"
        case .averageTemplate:
            return method == .allenIAR
                ? "Building running artifact templates"
                : "Building artifact templates"
        case .localTemplate:
            let reducer = method.weightsDonorsByDistance ? "distance-weighted" : "median"
            return method.fitsTemplateScale
                ? "Building \(reducer) templates and fitting the scale"
                : "Building \(reducer) artifact templates"
        }
    }

    /// Formats the current model settings and supplied GPU/PNS flags for the completion
    /// status. Detailed actual execution information lives in the engine audit report.
    private func summaryMessage(usesGPU: Bool, hasPNS: Bool) -> String {
        var parts: [String] = ["\(trMarkerCode) markers"]
        if method.isFASTR, effectiveAcquisitionGroupCount > 1 {
            parts.append("\(effectiveAcquisitionGroupCount) acquisition groups/TR")
            if acquisitionTimingMode == .slicesAndMultiband {
                parts.append("\(slicesPerVolume) slices, MB\(multibandFactor)")
            } else if acquisitionTimingMode == .jsonSidecar {
                parts.append(useJSONSliceTiming ? "JSON timing" : "evenly spaced groups")
            }
        } else if method.supportsSliceEpochs, slicesPerVolume > 1 {
            parts.append("\(slicesPerVolume) groups/volume")
        }
        switch method.engine {
        case .sliceTemplate:
            parts.append("\(donorVolumes) donor epochs")
            parts.append("\(templateScaling.label.lowercased()) scaling")
            if donorRanking == .squaredCorrelation { parts.append("squared-r donors") }
            if obsSelection != .off { parts.append("OBS \(obsSelection.label.lowercased())") }
            let templateOnly = templateOnlyChannels.count
            if templateOnly > 0 { parts.append("\(templateOnly) template-only channels") }
        case .averageTemplate:
            if method == .allenIAR {
                parts.append("\(allenSectionEpochs)-epoch sections")
                parts.append("gate \(String(format: "%.3f", allenCorrelationGate))")
            }
        case .localTemplate:
            let reducer = method.weightsDonorsByDistance ? "distance-weighted" : "median"
            parts.append("\(reducer) template, \(donorVolumes) donor volumes")
            if method.fitsTemplateScale { parts.append("least-squares fit") }
            if localRejectsUncorrelatedDonors {
                parts.append("donor r ≥ \(String(format: "%.2f", localMinimumDonorCorrelation))")
            }
        }
        if ancEnabled, method.isFASTR || method == .allenIAR {
            parts.append("ANC\(ancSliceHighPass ? " slice-rate HPF" : "")")
        }
        if usesGPU { parts.append("Metal GPU") }
        let censored = highMotionVolumeSet().count
        if censored > 0, method != .moosmann { parts.append("\(censored) high-motion TRs excluded") }
        if hasPNS { parts.append("PNS included") }
        return "Applied \(method.label) correction (\(parts.joined(separator: ", ")))."
    }

    // MARK: - Run reports

    /// Compares the motion series currently loaded against the one a restored
    /// step recorded.
    ///
    /// Three outcomes, and the middle one is the reason this is not a `Bool`:
    /// the step recorded no fingerprint (nothing to check — an older script, or
    /// a correction that used no motion), the fingerprints agree (nil), or they
    /// disagree, including the case where the step used a motion file and this
    /// session has none loaded at all.
    func motionSourceMismatch(restoring parameters: [String: String]) -> String? {
        guard let recorded = MotionSourceFingerprint(parameters: parameters) else { return nil }
        guard let current = motionParameters?.currentFingerprint else {
            return "This step used motion file \(recorded.name); no motion file is loaded."
        }
        guard let difference = current.mismatch(against: recorded) else { return nil }
        return "Motion input differs from the one this step recorded: \(difference)."
    }

    nonisolated static let operation = "mriGradientCorrection"

    /// Report for the two engines that return `GradientCorrectionDiagnostics`.
    ///
    /// Warnings are grouped and counted rather than listed one per epoch: a
    /// recording with nine thousand epochs can raise thousands of them, and
    /// "templateScaleRejected x14" is the fact a reviewer needs, with the epoch
    /// numbers only useful for the handful of cases that are rare enough to
    /// chase individually.
    /// Converts engine diagnostics to deterministic audit lines with counts and bounded
    /// examples. Being nonisolated allows this pure formatter to run on the worker.
    nonisolated static func report(
        for diagnostics: GradientCorrectionDiagnostics,
        method: String
    ) -> [String] {
        var lines: [String] = []
        let corrected = diagnostics.correctedEpochCount
        let uncorrected = diagnostics.epochs.count - corrected
        lines.append(
            "\(operation) result: method=\(method), backend=\(diagnostics.computeBackend.rawValue), "
            + "epochs=\(diagnostics.epochCount), period=\(diagnostics.period), "
            + "corrected=\(corrected), uncorrected=\(uncorrected), "
            + "referenceChannel=\(diagnostics.referenceChannel + 1)"
        )
        if !diagnostics.protectedTemporalTargets.isEmpty {
            lines.append("\(operation) eventProtection: temporalTargets=\(diagnostics.protectedTemporalTargets.count)")
        }

        if !diagnostics.highMotionVolumes.isEmpty {
            let volumes = diagnostics.highMotionVolumes.sorted()
            lines.append(
                "\(operation) excluded: highMotionVolumes=\(volumes.count) (\(volumes.prefix(20).map(String.init).joined(separator: ",")))"
            )
        }

        var counts: [String: Int] = [:]
        var examples: [String: [Int]] = [:]
        for warning in diagnostics.warnings {
            let (kind, epoch) = Self.classify(warning)
            counts[kind, default: 0] += 1
            if let epoch, (examples[kind]?.count ?? 0) < 10 {
                examples[kind, default: []].append(epoch)
            }
        }
        for kind in counts.keys.sorted() {
            var line = "\(operation) warning: \(kind) x\(counts[kind] ?? 0)"
            if let epochs = examples[kind], !epochs.isEmpty {
                let shown = epochs.map(String.init).joined(separator: ",")
                line += " (epochs \(shown)\((counts[kind] ?? 0) > epochs.count ? ", …" : ""))"
            }
            lines.append(line)
        }

        if !diagnostics.obsComponentCounts.isEmpty {
            let components = diagnostics.obsComponentCounts.map(String.init).joined(separator: ",")
            lines.append("\(operation) obs: componentsPerChunk=\(components)")
        }
        if !diagnostics.ancAppliedChannels.isEmpty {
            lines.append("\(operation) anc: appliedChannels=\(diagnostics.ancAppliedChannels.count)")
        }
        return lines
    }

    /// Report for the local-template engine, whose diagnostics are per event.
    /// Formats local-template event skips and rejected donors. This overload receives
    /// no actual backend field; its result line currently uses a fixed cpu label.
    nonisolated static func report(
        for summaries: [LocalTemplateEventSummary],
        method: String,
        correlationFloor: Double?
    ) -> [String] {
        var lines: [String] = []
        let skipped = summaries.filter { $0.skippedReason != nil }
        lines.append(
            "\(operation) result: method=\(method), backend=cpu, "
            + "events=\(summaries.count), corrected=\(summaries.count - skipped.count), "
            + "skipped=\(skipped.count)"
        )

        var byReason: [String: [Int]] = [:]
        for summary in skipped {
            guard let reason = summary.skippedReason else { continue }
            byReason[reason.rawValue, default: []].append(summary.eventIndex)
        }
        for reason in byReason.keys.sorted() {
            let events = byReason[reason] ?? []
            let shown = events.prefix(20).map(String.init).joined(separator: ",")
            lines.append(
                "\(operation) skipped: \(reason) x\(events.count) "
                + "(events \(shown)\(events.count > 20 ? ", …" : ""))"
            )
        }

        if let floor = correlationFloor {
            let rejected = summaries.flatMap(\.rejectedDonors)
            let affected = summaries.filter { !$0.rejectedDonors.isEmpty }.count
            var line = "\(operation) donors: correlationFloor=\(String(format: "%.3f", floor)), "
                + "rejected=\(rejected.count) across \(affected) events"
            if let worst = rejected.min(by: { $0.correlation < $1.correlation }) {
                line += ", lowest r=\(String(format: "%.3f", worst.correlation))"
            }
            lines.append(line)
        }
        return lines
    }

    /// Warning kind plus the epoch it names, for grouping.
    /// Maps a warning to its audit grouping key and optional numeric identifier.
    /// The identifier is usually an epoch/chunk start, but ANC warnings use a channel.
    nonisolated private static func classify(_ warning: GradientCorrectionWarning) -> (String, Int?) {
        switch warning {
        case .epochOutOfBounds(let epoch): return ("epochOutOfBounds", epoch)
        case .noEligibleDonors(let epoch): return ("noEligibleDonors", epoch)
        case .degenerateTemplate(let epoch): return ("degenerateTemplate", epoch)
        case .templateScaleRejected(let epoch): return ("templateScaleRejected", epoch)
        case .donorsCrossedMotionBarrier(let epoch): return ("donorsCrossedMotionBarrier", epoch)
        case .correlationDonorsFellBack(let epoch): return ("correlationDonorsFellBack", epoch)
        case .motionUnavailableForScheme: return ("motionUnavailableForScheme", nil)
        case .noSupraThresholdMotion: return ("noSupraThresholdMotion", nil)
        case .motionRowsFrontPadded(let count): return ("motionRowsFrontPadded(\(count))", nil)
        case .motionRowsTruncated(let count): return ("motionRowsTruncated(\(count))", nil)
        case .obsChunkTooSmall: return ("obsChunkTooSmall", nil)
        case .obsBasisUnavailable(let start): return ("obsBasisUnavailable", start)
        case .obsResidualBelowFloor(let start): return ("obsResidualBelowFloor", start)
        case .ancSkippedForUninformativeReference(let channel): return ("ancSkipped", channel)
        }
    }

    /// Creates shared progress stages, including PNS only when it will be processed.
    private func beginOperationProgress(subtitle: String, hasPNS: Bool, phase: String) {
        var stages = ["Preparing", "EEG correction"]
        if hasPNS { stages.append("PNS correction") }
        stages.append("Finalizing")
        operationProgress = .started(
            source: "MRI",
            title: "MRI Gradient Removal",
            subtitle: subtitle,
            phase: phase,
            stages: stages
        ).updating(fraction: 0.02, phase: phase, activeStage: 0)
    }

    /// Maps worker fractions into 6–94% display progress, reserving room for preparation
    /// and finalization. EEG/PNS split 70/30 when both run; channel counts shown are
    /// estimates derived from phase progress, not individual completion callbacks.
    private func updateCorrectionProgress(
        _ workerFraction: Double,
        hasPNS: Bool,
        eegChannels: Int,
        pnsChannels: Int,
        phase: String
    ) {
        let bounded = min(max(workerFraction, 0), 1)
        let isPNS = hasPNS && bounded >= 0.70
        let localFraction = isPNS
            ? min(max((bounded - 0.70) / 0.30, 0), 1)
            : min(max(bounded / (hasPNS ? 0.70 : 1), 0), 1)
        let count = isPNS ? pnsChannels : eegChannels
        let completed = min(count, max(0, Int((localFraction * Double(count)).rounded())))
        let target = isPNS ? "PNS" : "EEG"
        let displayFraction = 0.06 + 0.88 * bounded
        progress = displayFraction
        let stage = isPNS ? 2 : 1
        operationProgress = operationProgress?.updating(
            fraction: displayFraction,
            phase: isPNS ? "Correcting PNS channels" : phase,
            detail: count > 0 ? "\(target) channels \(completed) of \(count)" : nil,
            activeStage: stage
        )
    }

    /// Moves progress to the final stage at 98% while corrected signals and reports are published.
    private func updateFinalizingProgress() {
        progress = 0.98
        guard let current = operationProgress else { return }
        operationProgress = current.updating(
            fraction: 0.98,
            phase: "Finalizing corrected signal",
            activeStage: current.stages.count - 1
        )
    }
}
