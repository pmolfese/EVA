//
//  WaveformView.swift
//  EVA
//
//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.
//
//  Recording content view: scrolling multi-channel EEG waveforms, an event
//  track, a double-click-to-open scalp topomap, and an events panel.
//
//  ---------------------------------------------------------------------------
//  ADDING NEW UI HERE? PLEASE DON'T. (ROADMAP Priority 1, B5)
//
//  New view code goes in a standalone `View` struct that takes value inputs and
//  action closures — see `WaveformChannelRows.swift` for the pattern. The
//  `extension WaveformView` files are legacy: they are functions on one giant
//  struct, so SwiftUI has no per-child dependency boundary and every
//  AttributeGraph node that captures `self` copies the whole view. That copy is
//  a real, measured cost (`initializeWithCopy for WaveformView`, still ~1.5% of
//  the main thread and spiking during selection drags in `trace2.trace`).
//
//  Likewise, new *state* goes on one of the `@Observable` UI models in
//  `WaveformUIModels.swift` (hung off `RecordingStore`), not in a new `@State`
//  here. State behind a reference is not copied with the struct, Observation
//  tracks it per property, and menu-bar commands and the planned REWIND history
//  tree can reach it without a live view.
//
//  This file went 15,400 → ~2,700 lines once, then grew back to 3,014. The
//  point of the note is to stop that happening a third time.
//  ---------------------------------------------------------------------------
//

import Accelerate
import AppKit
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Selectable MR gradient-artifact removal algorithm.
/// Which correction engine a method runs on.
///
/// EVA has three clean-room gradient engines, all under
/// `EVA/Gradient/`. They are separate implementations rather than one
/// configurable pipeline because the families genuinely differ: local-template
/// averaging, AMRI-style robust reduction, and slice-epoch FASTR with OBS/ANC
/// each have their own donor rules, guardrails, and diagnostics.
enum MRIGradientEngine {
    /// `GradientAAS` — local-neighbour and Allen-style average templates.
    case averageTemplate
    /// `LocalTemplateArtifactCorrector` — AMRI-style median/weighted templates.
    case localTemplate
    /// `GradientTemplateCorrector` — the FASTR family.
    case sliceTemplate
}

/// The top-level split the MRI sheet presents: whole-epoch template methods on
/// one side, slice-based methods on the other.
///
/// This is a user-facing grouping, not an engine boundary — the Template tab
/// spans two engines — because the distinction that matters when choosing is
/// "one template per volume" versus "subdivide the volume and model the
/// residual".
enum MRIGradientCategory: String, CaseIterable, Identifiable {
    case template = "Template"
    // Keep the persisted raw value stable; `label` is the user-facing name.
    case fastr = "FASTR"

    /// Stable category identity for SwiftUI pickers.
    var id: String { rawValue }

    /// User-facing name of the gradient-correction family.
    var label: String {
        switch self {
        case .template: return "Template"
        case .fastr: return "FASTR family"
        }
    }

    /// Methods offered in the picker: everything in this family that is not
    /// retired. A retired method still exists and still runs — a replay file
    /// that names one must reproduce, and `MRIGradientMethod(rawValue:)` still
    /// resolves it — it is only withdrawn from new selections.
    var methods: [MRIGradientMethod] {
        MRIGradientMethod.allCases.filter { $0.category == self && !$0.isDeprecated }
    }

    /// Every method in this family, retired ones included.
    var allMethods: [MRIGradientMethod] {
        MRIGradientMethod.allCases.filter { $0.category == self }
    }
}

enum MRIGradientMethod: String, CaseIterable, Identifiable {
    /// Average artifact subtraction — EVA's local-neighbour volume template.
    ///
    /// Retired 2026-08-09. It existed because it was the fast option, and that
    /// is no longer a distinction: the local-template and FASTR engines are now
    /// GPU-backed and MAS runs a 64-channel ten-minute recording in about a
    /// tenth of a second. MAS is the nearer replacement — the same
    /// local-neighbour template, reduced with a median that resists a single
    /// contaminated donor.
    case aas = "AAS"
    /// Median artifact subtraction — same per-TR template, elementwise median
    /// instead of a weighted mean across donor TRs. Inspired by `amri_eeg_gac.m`
    /// (AMRI toolbox, NINDS/NIH; see THIRD_PARTY_NOTICES.md).
    case mas = "MAS"
    /// Median artifact regression — MAS template, scaled by a least-squares
    /// fit before subtracting. Inspired by `amri_eeg_gac.m`.
    case mar = "MAR"
    /// FMRIB Artifact Slice Template Removal (Niazy 2005) with OBS/ANC.
    case fastr = "FASTR"
    /// FASTR with Moosmann (2009) realignment-parameter-informed averaging.
    case moosmann = "Moosmann"
    /// FASTR with FARM (van der Meer 2010) most-correlated-epoch averaging.
    case farm = "FARM"
    /// Allen et al. (2000) imaging artifact reduction: fixed running sections,
    /// correlation-gated template updates, and ANC.
    case allenIAR = "Allen IAR"
    /// Weighted average artifact subtraction — the local template family with an
    /// exponentially weighted reducer, so nearer donors count for more.
    case waas = "wAAS"
    /// Weighted average artifact regression — wAAS plus a least-squares fit.
    case waar = "wAAR"

    /// Persisted method identity, also used by SwiftUI lists.
    var id: String { rawValue }

    /// Display name. Kept separate from `rawValue`, which is the persistence key
    /// and must stay stable across renames.
    var label: String {
        switch self {
        case .aas: return "Fast AAS"
        case .allenIAR: return "Allen AAS"
        case .mas: return "MAS"
        case .mar: return "MAR"
        case .waas: return "wAAS"
        case .waar: return "wAAR"
        case .fastr: return "FASTR-like"
        case .moosmann: return "Moosmann"
        case .farm: return "FARM-style (experimental)"
        }
    }

    /// Group the method by its user-facing family; this is distinct from its execution engine.
    var category: MRIGradientCategory {
        switch self {
        case .aas, .allenIAR, .mas, .mar, .waas, .waar: return .template
        case .fastr, .moosmann, .farm: return .fastr
        }
    }

    /// Withdrawn from the picker but still resolvable and still runnable, so
    /// existing eva.xml files keep reproducing.
    var isDeprecated: Bool { self == .aas }

    /// Why it was retired, and what to use instead. Shown in the sheet when a
    /// replay selects one.
    var deprecationNote: String? {
        switch self {
        case .aas:
            return "Fast AAS has been retired: it existed to be the quick option, and the other methods are now GPU-backed and faster. Allen AAS is the default in its place; MAS is the nearer match if you specifically want a local-neighbour template. Existing files that select Fast AAS still reproduce exactly."
        default:
            return nil
        }
    }

    /// Choose the implementation engine that will execute this method.
    var engine: MRIGradientEngine {
        switch self {
        case .aas, .allenIAR: return .averageTemplate
        case .mas, .mar, .waas, .waar: return .localTemplate
        case .fastr, .moosmann, .farm: return .sliceTemplate
        }
    }

    /// Whether the template is a least-squares-scaled fit rather than a plain
    /// subtraction. Only meaningful for the local-template engine.
    var fitsTemplateScale: Bool { self == .mar || self == .waar }

    /// Whether donors are weighted by temporal distance rather than reduced with
    /// an unweighted median.
    var weightsDonorsByDistance: Bool { self == .waas || self == .waar }

    /// Whether this method runs the FASTR pipeline (slice/OBS/ANC options apply).
    var isFASTR: Bool { engine == .sliceTemplate }

    /// Whether volumes are subdivided into slice epochs, which decides whether
    /// the slices-per-volume control and the slice-rate ANC cutoff mean anything.
    var supportsSliceEpochs: Bool { isFASTR || self == .allenIAR }

    /// Whether the method reads motion parameters at all.
    var usesMotion: Bool { self == .moosmann }

    /// Whether a donor-volume count means anything for this method.
    ///
    /// Allen AAS builds a running template over a fixed section of epochs rather
    /// than a neighbourhood of the target, so it is sized by "Section epochs"
    /// instead. Showing a donor count there would be offering a control the
    /// engine never reads.
    var usesDonorWindow: Bool { self != .allenIAR }
}

/// Composition point for a single recording window. Read RecordingStore for shared
/// per-recording state and WaveformUIModels for transient presentation state.
/// Feature models own processing settings/results; the extensions in this subsystem
/// connect them to actions, sheets and history. A view refresh is not a processing
/// commit. Follow WaveformHistoryRail when tracing how changed results become history.
struct WaveformView: View {
    var recording: MFFRecording
    /// Non-nil only when this window was created by "Fork to New Window" —
    /// see `PendingWindowForks` and `applyForkSeed()`. `nil` for every
    /// ordinary open.
    let forkSeed: PendingWindowForks.Payload?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) var openWindow
    @Environment(ChannelGoodnessSettings.self) var goodnessSettings
    @Environment(SegmentGoodnessSettings.self) var segmentGoodnessSettings
    @Environment(ProcessingDefaults.self) var processingDefaults
    @Environment(BatchController.self) var batch
    /// Guards batch auto-start to once per freshly-built (per-recording) view.
    @State private var batchStarted = false
    /// This recording's user markers, pre-filtered and projected to value
    /// signatures by `WaveformMarkerContainer` (A3). Passing them in — rather than
    /// hosting the `@Query` here — keeps a `UserMarker` table change from
    /// re-evaluating the whole `WaveformView` body; only the tiny container
    /// re-runs, and this view re-renders only when its own markers actually change.
    let userMarkers: [WaveformUserMarkerSignature]

    @AppStorage(ToolbarButtonLabels.storageKey) private var showsToolbarButtonLabels = true
    @AppStorage(EVAGeneralPreferences.pixelAdaptiveWaveformRenderingKey) var usesPixelAdaptiveWaveformRendering = true
    @AppStorage(EVAGeneralPreferences.waveformTimeMarkersAcrossTracesKey) var showsTimeMarkersAcrossTraces = false
    @AppStorage(EVAGeneralPreferences.waveformTimeMarkerStyleKey) var waveformTimeMarkerStyleData = WaveformTimeMarkerStyle.defaultData
    @AppStorage(EVAGeneralPreferences.waveformZeroLineColorKey) var waveformZeroLineColorData = WaveformZeroLineColor.defaultData
    @AppStorage(EVAGeneralPreferences.traceOverflowEnabledKey) var allowsTraceOverflow = false
    @AppStorage(EVAGeneralPreferences.traceOverflowHeightKey)
    var traceOverflowHeightPreference = EVAGeneralPreferences.defaultTraceOverflowHeight
    @AppStorage(EVAGeneralPreferences.traceClipIndicatorsKey) var showsTraceClipIndicators = false

    // @State keeps the observable reference stable across SwiftUI view reconstruction.
    // The forwarding properties below mutate that reference, so their setters are
    // nonmutating even though WaveformView itself is a value-type struct.
    @State var recordingStore = RecordingStore()
    /// Amplitude represented by half of a channel row, in microvolts.
    var amplitudeScale: Double {
        get { recordingStore.amplitudeScale }
        nonmutating set { recordingStore.amplitudeScale = newValue }
    }
    /// Horizontal magnification applied to the plotted sample positions.
    var timeScale: Double {
        get { recordingStore.timeScale }
        nonmutating set { recordingStore.timeScale = newValue }
    }
    /// Whether rows fit the viewport or maintain a requested visible channel count.
    var waveformDensityMode: WaveformDensityMode {
        get { recordingStore.waveformDensityMode }
        nonmutating set { recordingStore.waveformDensityMode = newValue }
    }
    /// Selected display-only channel subset; nil means all channels.
    var displayedChannelSetID: ChannelSet.ID? {
        get { recordingStore.displayedChannelSetID }
        nonmutating set { recordingStore.displayedChannelSetID = newValue }
    }
    /// Measured height available to the vertical channel viewport.
    var verticalWaveformViewportHeight: CGFloat {
        get { recordingStore.verticalWaveformViewportHeight }
        nonmutating set { recordingStore.verticalWaveformViewportHeight = newValue }
    }
    /// Read once per channel row in `waveformRow`, so it goes through the memo
    /// rather than decoding JSON per row per body pass. See
    /// `WaveformTimeMarkerStyleCache`.
    var waveformTimeMarkerStyle: WaveformTimeMarkerStyle {
        WaveformTimeMarkerStyleCache.style(for: waveformTimeMarkerStyleData)
    }
    /// Decode the saved zero-line style through a cache shared by repeated row rendering.
    var waveformZeroLineColor: WaveformZeroLineColor {
        WaveformZeroLineColorCache.color(for: waveformZeroLineColorData)
    }
    /// Horizontal scroll offset in plot-content points.
    var horizontalOffset: CGFloat {
        get { recordingStore.horizontalOffset }
        nonmutating set { recordingStore.horizontalOffset = newValue }
    }
    /// Measured visible width of the horizontal plot viewport.
    var horizontalViewportWidth: CGFloat {
        get { recordingStore.horizontalViewportWidth }
        nonmutating set { recordingStore.horizontalViewportWidth = newValue }
    }
    /// Shared SwiftUI scroll-position handle used for programmatic jumps.
    var horizontalScrollPosition: ScrollPosition {
        get { recordingStore.horizontalScrollPosition }
        nonmutating set { recordingStore.horizontalScrollPosition = newValue }
    }
    @State var horizontalJumpValue: Double = 0
    @State var isSyncingSliderFromScroll = false
    @State var isOptionKeyPressed = false
    @State private var optionKeyMonitor: Any?
    // B4: events-panel and selection state now live on `recordingStore.events` /
    // `recordingStore.selection`. These forwarders keep every existing call site
    // in the ~20 `extension WaveformView` files working unchanged; they come out
    // as children start reading the store directly.
    /// Visibility of the events side panel.
    var showsEventsPanel: Bool {
        get { recordingStore.events.showsEventsPanel }
        nonmutating set { recordingStore.events.showsEventsPanel = newValue }
    }
    /// Selected event identity shared by the track and events list.
    var selectedEventID: MFFEvent.ID? {
        get { recordingStore.events.selectedEventID }
        nonmutating set { recordingStore.events.selectedEventID = newValue }
    }
    /// Artifact event whose window is highlighted in the waveform (tap its flag).
    var highlightedArtifactEvent: MFFEvent? {
        get { recordingStore.selection.highlightedArtifactEvent }
        nonmutating set { recordingStore.selection.highlightedArtifactEvent = newValue }
    }
    /// Tint for the currently highlighted event span.
    var highlightedArtifactColor: Color {
        get { recordingStore.selection.highlightedArtifactColor }
        nonmutating set { recordingStore.selection.highlightedArtifactColor = newValue }
    }
    /// Event codes selected for category/group operations.
    var selectedEventCodes: Set<String> {
        get { recordingStore.events.selectedEventCodes }
        nonmutating set { recordingStore.events.selectedEventCodes = newValue }
    }
    /// Cached merge of recording events and generated overlays for the current display.
    private var displayedEventsCache: WaveformDisplayedEventsCache {
        get { recordingStore.events.displayedEventsCache }
        nonmutating set { recordingStore.events.displayedEventsCache = newValue }
    }
    /// Cached event-source summary used to determine the marker lane count.
    private var eventTrackSourceSummary: EventTrackSourceSummary {
        get { recordingStore.events.eventTrackSourceSummary }
        nonmutating set { recordingStore.events.eventTrackSourceSummary = newValue }
    }
    /// Sample index driving the topography cursor; nil hides it.
    var topomapSample: Int? {
        get { recordingStore.selection.topomapSample }
        nonmutating set { recordingStore.selection.topomapSample = newValue }
    }
    /// Inclusive selected sample interval, or nil when no interval is selected.
    var selectedSampleRange: ClosedRange<Int>? {
        get { recordingStore.selection.selectedSampleRange }
        nonmutating set { recordingStore.selection.selectedSampleRange = newValue }
    }
    /// Drag anchor in sample coordinates while selecting a waveform interval.
    var dragSelectionStartSample: Int? {
        get { recordingStore.selection.dragSelectionStartSample }
        nonmutating set { recordingStore.selection.dragSelectionStartSample = newValue }
    }
    /// Current drag endpoint in sample coordinates.
    var dragSelectionEndSample: Int? {
        get { recordingStore.selection.dragSelectionEndSample }
        nonmutating set { recordingStore.selection.dragSelectionEndSample = newValue }
    }
    /// Sample under the most recent event-track context click.
    var eventTrackContextSample: Int? {
        get { recordingStore.selection.eventTrackContextSample }
        nonmutating set { recordingStore.selection.eventTrackContextSample = newValue }
    }
    /// Current per-sample hover information, cleared when hovering ends.
    var waveformHoverInfo: WaveformHoverInfo? {
        get { recordingStore.selection.waveformHoverInfo }
        nonmutating set { recordingStore.selection.waveformHoverInfo = newValue }
    }
    /// Timestamp of the last stationary click, used to detect a double-click
    /// manually inside the single waveform interaction gesture.
    var lastWaveformClick: (time: Date, x: CGFloat)? {
        get { recordingStore.selection.lastWaveformClick }
        nonmutating set { recordingStore.selection.lastWaveformClick = newValue }
    }
    /// Live global x of the scrolling waveform content's leading edge. Used to
    /// convert a gesture's global x into a scroll-independent content x.
    var waveformContentMinX: CGFloat {
        get { recordingStore.selection.waveformContentMinX }
        nonmutating set { recordingStore.selection.waveformContentMinX = newValue }
    }
    /// Physical-unit entry for the scale popover. Text rather than numbers so a
    /// half-typed value does not re-scale the view on every keystroke.
    @AppStorage(EVAGeneralPreferences.defaultSensitivityKey)
    private var defaultSensitivityPreference = EVAGeneralPreferences.defaultSensitivity
    @AppStorage(EVAGeneralPreferences.defaultSweepKey)
    private var defaultSweepPreference = EVAGeneralPreferences.defaultSweep
    /// Load can be re-entered (`loadIfNeeded`), and re-seeding would discard
    /// scale changes the user made after opening.
    @State private var hasSeededDisplayScale = false
    @State private var showsScaleUnitsPopover = false
    @State private var sensitivityEntry = ""
    @State private var sweepEntry = ""
    @State var detectsEyeBlinkArtifacts = false
    @State var detectsEyeMovementArtifacts = false
    /// Raw text buffers for the threshold-panel ocular-channel override fields
    /// (kept out of the config so mid-typing doesn't reparse the entry).
    /// Not `private`: bound by the single sheet host in `WaveformSheetHost.swift` (B3).
    @State var blinkChannelOverrideText = ""
    @State var movementChannelOverrideText = ""
    // ECG / QRS detection domain, extracted into an L4 store.
    @State var ecg: ECGDetectionViewModel
    // BCG detection
    // BCG detection domain, extracted into an L4 store (REFACTOR.md).
    @State var bcg: BCGDetectionViewModel
    // Artifact detection + cleaning domain, extracted into an L4 store. See
    // REFACTOR.md slice 5.
    @State var artifactVM: ArtifactViewModel
    // "Define Artifact" template-detection domain, extracted into an L4 store
    // (REFACTOR.md — analysis-domain slice).
    @State var template: ArtifactTemplateViewModel
    // Dedicated MAAC saccadic-spike detection / canonical-template workflow.
    @State var saccadicSpike: SaccadicSpikeViewModel
    // Dedicated MAAC-2 continuous corneo-retinal dipole workflow.
    @State var corneoRetinal: CorneoRetinalViewModel
    // Dedicated MAAC-3 movement detection and marker-review workflow.
    @State var movementPCA: MovementPCAViewModel
    // Dedicated MAAC-4 muscle BSS-CCA detection and component-review workflow.
    @State var muscleBSSCCA: MuscleBSSCCAViewModel
    // Wavelet artifact explorer domain, extracted into an L4 store.
    @State var waveletExplorer: WaveletArtifactExplorerViewModel
    // ICA decomposition + component removal, extracted into an L4 store. See
    // REFACTOR.md slice 6.
    @State var ica: ICAViewModel
    // PSA epoching / averaging + averaged-data display, extracted into an L4
    // store. See REFACTOR.md slice 4.
    @State var epoching: EpochingViewModel
    // Moved to `EpochingViewModel` so the shared invalidation cascade can reach
    // them headlessly; forwarders keep existing call sites unchanged.
    /// Concatenated unaveraged epochs retained by the epoching model.
    var segmentedEpochSignal: MFFSignalData? {
        get { epoching.segmentedEpochSignal }
        nonmutating set { epoching.segmentedEpochSignal = newValue }
    }
    /// Metadata describing each interval in the concatenated unaveraged epoch signal.
    var segmentedEpochSegments: [EpochSegment] {
        get { epoching.segmentedEpochSegments }
        nonmutating set { epoching.segmentedEpochSegments = newValue }
    }
    // Single Trial Analysis domain, extracted into an L4 store — reads the
    // raw per-trial epochs above (segmentedEpochSignal/segmentedEpochSegments),
    // not epoching's averaged output.
    @State var singleTrial: SingleTrialAnalysisViewModel
    @State var eegAnalysis: EEGAnalysisViewModel
    @State var rhythmicityExplorer: RhythmicityExplorerViewModel

    // Band-pass / notch filtering (applied to the active base signal).
    /// Filtering domain (band-pass / line-noise / average-reference), extracted
    /// into an L4 store. See REFACTOR.md.
    @State var filter: FilterViewModel
    @State var showsFilterPopover = false
    @State var showsFilterLineNoiseOptions = false
    @State var showsFilterAdvanced = false
    // Wavelet artifact reduction pipeline stage.
    // Wavelet-reduction domain, extracted into an L4 store. See REFACTOR.md slice 3.
    @State var wavelet: WaveletReductionViewModel
    // Experimental component-space wavelet stage. Kept distinct from ordinary
    // ICA removal because W-ICA thresholds activations instead of rejecting ICs.
    @State var wica: WICAViewModel
    // B4: status and physio display state now live on `recordingStore.status` /
    // `recordingStore.physio`.
    /// Whether the current channel-operation status should be styled as an error.
    var channelStatusIsError: Bool {
        get { recordingStore.status.channelStatusIsError }
        nonmutating set { recordingStore.status.channelStatusIsError = newValue }
    }
    // Scrollable status history (newest first), shown when the status area is clicked.
    /// Shared bounded history of status messages.
    private var statusHistory: [StatusHistoryEntry] {
        get { recordingStore.status.statusHistory }
        nonmutating set { recordingStore.status.statusHistory = newValue }
    }
    /// Last recorded text per source, used to avoid logging unchanged messages repeatedly.
    private var lastRecordedStatusBySource: [String: String] {
        get { recordingStore.status.lastRecordedStatusBySource }
        nonmutating set { recordingStore.status.lastRecordedStatusBySource = newValue }
    }
    // Physio (PNS) channel display. Shown by default when present; pinned below
    // the EEG channels and synced to the EEG time axis.
    /// Visibility of the pinned physiological-channel pane.
    var showsPhysioChannels: Bool {
        get { recordingStore.physio.showsPhysioChannels }
        nonmutating set { recordingStore.physio.showsPhysioChannels = newValue }
    }
    /// Amplitude ranges used to scale physiological traces.
    var physioRanges: [ClosedRange<Float>] {
        get { recordingStore.physio.ranges }
        nonmutating set { recordingStore.physio.ranges = newValue }
    }
    /// Per-channel physiological display magnification overrides.
    var physioScaleFactors: [Int: Double] {
        get { recordingStore.physio.scaleFactors }
        nonmutating set { recordingStore.physio.scaleFactors = newValue }
    }
    /// Physiological channels using the maximum-scale display option.
    var physioMaxScaledChannels: Set<Int> {
        get { recordingStore.physio.maxScaledChannels }
        nonmutating set { recordingStore.physio.maxScaledChannels = newValue }
    }
    /// Indices of physiological traces whose display polarity is inverted.
    var physioFlippedPolarity: Set<Int> {
        get { recordingStore.physio.flippedPolarity }
        nonmutating set { recordingStore.physio.flippedPolarity = newValue }
    }
    /// User-assigned renames for physio channels (keyed by merged channel index).
    var physioChannelRenames: [Int: String] {
        get { recordingStore.physio.channelRenames }
        nonmutating set { recordingStore.physio.channelRenames = newValue }
    }
    /// Index of the channel currently being renamed (nil when no rename in progress).
    var physioRenameTarget: Int? {
        get { recordingStore.physio.renameTarget }
        nonmutating set { recordingStore.physio.renameTarget = newValue }
    }
    /// Synthetic PNS channels created from ICA components.
    var syntheticPNSChannels: [SyntheticPNSChannel] {
        get { recordingStore.physio.syntheticPNSChannels }
        nonmutating set { recordingStore.physio.syntheticPNSChannels = newValue }
    }


    // MRI gradient-artifact removal domain (AAS / FASTR / FARM / Moosmann),
    // extracted into an L4 store. See REFACTOR.md slice 2.
    @State var gradient: GradientViewModel
    @State var replay = ReplayController()

    // Per-channel state, shared with the menu-bar Channels commands.
    /// Shared channel visibility, bad-channel, interpolation and health state.
    var channels: ChannelModel { recordingStore.channels }
    /// Serializes major processing operations (filter, gradient, ICA, wavelet
    /// reduction, artifact cleaning, channel/segment health, PSA, BCG, EEG
    /// analysis) so at most one runs at a time even if triggered back to
    /// back. Lives on `RecordingStore` (not owned here) so standalone VMs
    /// that only hold `store` can reach it too.
    var processingQueue: ProcessingQueue { recordingStore.processingQueue }
    @State var electrodeGeometry: ElectrodeGeometry?
    /// Latest channel-operation status text.
    var channelStatusMessage: String? {
        get { recordingStore.status.channelStatusMessage }
        nonmutating set { recordingStore.status.channelStatusMessage = newValue }
    }
    @State private var channelLabelMetricsExportRequest = 0
    // Channel-health coordination, extracted into an L4 store (REFACTOR.md).
    @State var chanHealth: ChannelHealthViewModel
    // Not `private`: read by the single sheet host in `WaveformSheetHost.swift` (B3).
    @State var showsChannelGoodnessSettings = false
    @State private var channelGoodnessSettingsRequest = 0
    // Segment-health domain, extracted into an L4 store (REFACTOR.md).
    @State var segHealth: SegmentHealthViewModel
    @State private var resetToOriginalRequest = 0
    @State private var mffExportRequest = 0
    @State private var copyProcessingRequest = 0
    @State private var datasetInfoRequest = 0
    // Not `private`: read by the single sheet host in `WaveformSheetHost.swift` (B3).
    @State var showsDatasetInfo = false
    @State private var importPhysioRequest = 0
    @State var showsPhysioImportSheet = false
    /// Set to scroll the channel list to that row (e.g. from a topomap/butterfly
    /// click); `.scrollPosition(id:)` on the vertical channel ScrollView consumes it.
    var scrollToChannelRequest: Int? {
        get { recordingStore.selection.scrollToChannelRequest }
        nonmutating set { recordingStore.selection.scrollToChannelRequest = newValue }
    }
    @State var showsChannelInspector = false
    /// A/B compare against another open window (ROADMAP RW-1 item 10).
    @State var showsWindowComparison = false
    /// Identifies which windows are the *same* experiment. Forking copies the
    /// parent's, so a window and everything forked from it share one; opening
    /// the same file again independently gets a new one. See
    /// `WindowComparisonRegistry`.
    @State var comparisonGroupID = UUID()
    /// The node this window was forked at, when it was a fork — shown so a
    /// comparison says where the two lineages parted.
    @State var comparisonForkedFromNode: String?
    @State var channelInspectorSelection: ChannelInspectorSelection = .channel(0)
    @State var channelInspectorOverlayEnabled = true
    @State var channelInspectorShowsStandardError = false
    @State var showsPSASummaryBubble = false
    @State var showsMatrixRejectionsBubble = false
    @State var showsPerEpochBadChannelsBubble = false
    @State var showsAverageSNRHelp = false
    @State var averageSNRSortOrder: [KeyPathComparator<AverageSNRRow>] = [
        KeyPathComparator(\AverageSNRRow.category, order: .forward)
    ]
    // B4: category-group popover state now lives on `recordingStore.events`.
    /// Event codes selected while composing a category group.
    var categoryGroupSelectedCodes: Set<String> {
        get { recordingStore.events.categoryGroupSelectedCodes }
        nonmutating set { recordingStore.events.categoryGroupSelectedCodes = newValue }
    }
    /// Visibility of the category-group editor.
    var showsCategoryGroupPopover: Bool {
        get { recordingStore.events.showsCategoryGroupPopover }
        nonmutating set { recordingStore.events.showsCategoryGroupPopover = newValue }
    }
    /// Current category grouping strategy.
    var categoryGroupMode: CategoryGroupMode {
        get { recordingStore.events.categoryGroupMode }
        nonmutating set { recordingStore.events.categoryGroupMode = newValue }
    }
    /// Editable name for the category group being created.
    var categoryGroupName: String {
        get { recordingStore.events.categoryGroupName }
        nonmutating set { recordingStore.events.categoryGroupName = newValue }
    }
    /// Source event code used by the regular-expression grouping editor.
    var categoryRegexSourceCode: String {
        get { recordingStore.events.categoryRegexSourceCode }
        nonmutating set { recordingStore.events.categoryRegexSourceCode = newValue }
    }
    /// Editable regular expression used to derive category groups.
    var categoryRegexPattern: String {
        get { recordingStore.events.categoryRegexPattern }
        nonmutating set { recordingStore.events.categoryRegexPattern = newValue }
    }
    /// Event metadata field tested by the category regular expression.
    var categoryRegexMatchField: CategoryRegexMatchField {
        get { recordingStore.events.categoryRegexMatchField }
        nonmutating set { recordingStore.events.categoryRegexMatchField = newValue }
    }
    /// Draft text in the physiological-channel rename editor.
    var physioRenameText: String {
        get { recordingStore.physio.renameText }
        nonmutating set { recordingStore.physio.renameText = newValue }
    }
    /// Visibility of the full status-history presentation.
    var showsStatusHistory: Bool {
        get { recordingStore.status.showsStatusHistory }
        nonmutating set { recordingStore.status.showsStatusHistory = newValue }
    }
    /// Visibility of the recent processing-history presentation.
    var showsRecentProcessingHistory: Bool {
        get { recordingStore.status.showsRecentProcessingHistory }
        nonmutating set { recordingStore.status.showsRecentProcessingHistory = newValue }
    }
    @State var isExportingMFF = false
    @State var mffExportStatusMessage: String?
    @State var recordingSessionID = UUID()
    /// True while `reDeriveHistory` is rebuilding an evicted node's pipeline
    /// state from its steps — drives the "Rebuilding…" overlay so a slow
    /// re-derivation on a large recording reads as work in progress rather
    /// than a frozen click.
    @State var isReDerivingHistory = false
    /// The in-flight history re-derivation, so a newer click (or closing the
    /// file) can cancel it rather than leaving minutes of work running for a
    /// node nobody is waiting on. Publication safety is separate and belongs to
    /// `RecordingStore.historyReDeriveRunner` — cancellation is cooperative, so
    /// a cancelled rebuild can still reach its end. See `reDeriveHistory`.
    @State var historyReDeriveTask: Task<Void, Never>?
    @State var waveletExplorerTask: Task<Void, Never>?
    @State var topographyTask: Task<Void, Never>?
    @State var artifactTemplateTask: Task<Void, Never>?
    @State var waveletReductionTask: Task<Void, Never>?
    @State var artifactCleaningTask: Task<Void, Never>?
    @State var icaTask: Task<Void, Never>?
    @State var icaRemovalTask: Task<Void, Never>?
    @State var psaTask: Task<Void, Never>?
    @State var snrTask: Task<Void, Never>?
    @State var filterTask: Task<Void, Never>?
    @State var gradientTask: Task<Void, Never>?
    @State var replayTask: Task<Void, Never>?
    @State var mffExportTask: Task<Void, Never>?
    @State var bcgTask: Task<Void, Never>?
    @State var bcgRefinementTask: Task<Void, Never>?
    @State var artifactIdentityRefreshTask: Task<Void, Never>?

    /// Keep the time slider visually comparable across sampling rates. The old
    /// fixed stride of 5 samples at 1000 Hz displayed about 200 plotted points/s.
    private let referenceDisplaySampleRate = 1_000.0
    private let referenceDisplaySampleStride = 5
    /// Derive row geometry from the viewport height, visible channel count and density mode.
    var waveformDensityGeometry: WaveformDensityGeometry {
        WaveformDensityLayout.geometry(
            mode: WaveformDensityLayout.effectiveMode(
                waveformDensityMode,
                availableChannelCount: displayedChannelCount
            ),
            viewportHeight: verticalWaveformViewportHeight
        )
    }
    /// Height of the drawable trace area within one channel row.
    var channelRowHeight: CGFloat { waveformDensityGeometry.rowHeight }
    /// Headroom a trace may travel past its row before the canvas clips it.
    ///
    /// The *only* thing the overflow preference changes. Row chrome lives in
    /// `channelRowBackdrop` either way, so switching the preference moves one
    /// variable rather than two — off is off, and turning it off cannot leave
    /// a previously-raised headroom behind, because the canvas is sized from
    /// this and nothing else.
    var channelOverflowHeight: CGFloat {
        guard allowsTraceOverflow else { return 0 }
        let baseline = max(WaveformScaleUnits.channelRowHeight, 1)
        return max(CGFloat(traceOverflowHeightPreference), 0) * channelRowHeight / baseline
    }
    private let eventTrackHeight: CGFloat = 64
    /// Vertical gap separating adjacent channel rows.
    var rowSpacing: CGFloat { waveformDensityGeometry.rowSpacing }
    let labelColumnWidth: CGFloat = 120
    private let geometryUpdateQuantum: CGFloat = 0.5
    private let jumpSliderUpdateQuantum = 0.0005
    private let eventsPanelWidth: CGFloat = 300
    private let topomapPanelWidth: CGFloat = 320
    private let butterflyPanelWidth: CGFloat = 360
    private let overlaidCategoriesPanelWidth: CGFloat = 380
    private let amplitudeScaleBounds: ClosedRange<Double> = 1...5_000
    private let sensitivityBounds: ClosedRange<Double> = 0.1...400
    let physioScaleOptions: [Double] = [8, 16, 32, 64]
    let physioScaleBounds: ClosedRange<Double> = 1...64

    /// Intersect allowed sensitivity with the range reachable at the current row height.
    private var sensitivitySliderBounds: ClosedRange<Double> {
        let physicallyReachableLower = WaveformScaleUnits.microvoltsPerMillimeter(
            amplitudeScale: amplitudeScaleBounds.lowerBound,
            rowHeight: channelRowHeight
        )
        let physicallyReachableUpper = WaveformScaleUnits.microvoltsPerMillimeter(
            amplitudeScale: amplitudeScaleBounds.upperBound,
            rowHeight: channelRowHeight
        )
        let lower = max(sensitivityBounds.lowerBound, physicallyReachableLower)
        let upper = min(sensitivityBounds.upperBound, physicallyReachableUpper)
        return lower...upper
    }

    /// Express sensitivity limits in logarithmic slider coordinates.
    private var amplitudeScaleSliderBounds: ClosedRange<Double> {
        log10(sensitivitySliderBounds.lowerBound)...log10(sensitivitySliderBounds.upperBound)
    }

    /// Bridge the logarithmic slider to physical sensitivity: read log10, write 10 to that power.
    private var amplitudeScaleSliderBinding: Binding<Double> {
        Binding(
            get: {
                log10(min(
                    max(currentSensitivity, sensitivitySliderBounds.lowerBound),
                    sensitivitySliderBounds.upperBound
                ))
            },
            set: { value in
                setSensitivity(pow(10, value))
            }
        )
    }

    /// Expose artifact commands as bindings and availability for the focused window’s menus.
    private var artifactMenuControls: ArtifactMenuControls {
        ArtifactMenuControls(
            artifacts: template.definedArtifacts,
            deleteRequest: $template.deletionRequest,
            deleteAllRequest: $template.deleteAllRequest,
            showsAppliedCorrection: Binding(
                get: { artifactVM.cleaningIsEnabled },
                set: { setArtifactCleaningEnabled($0) }
            ),
            appliedCorrectionAvailable: artifactVM.cleanedSignal != nil
        )
    }

    /// Expose the display-channel selection and compatible layout context to menu commands.
    private var displayChannelsControls: DisplayChannelsControls {
        DisplayChannelsControls(
            selectedSetID: displayChannelSetBinding,
            channelCount: displayChannelTotalCount,
            netType: displayChannelNetType
        )
    }

    /// Expose epoch display toggles and the current averaged-data mode to menu commands.
    private var psaControls: PSAViewControls {
        PSAViewControls(
            showButterfly: $epoching.showsButterflyPlot,
            showOverlaidCategories: $epoching.showsOverlaidCategories,
            averagedDisplayMode: $epoching.averagedDisplayMode,
            isAveraged: epoching.isAveraged
        )
    }

    /// Expose segment-health visibility, refresh requests and progress to menu commands.
    private var segmentHealthControls: SegmentHealthViewControls {
        SegmentHealthViewControls(
            showsHealth: $segHealth.shows,
            showsMouseOverHealth: $segHealth.showsMouseOver,
            detailsRequest: $segHealth.detailsRequest,
            refreshRequest: $segHealth.refreshRequest,
            isAvailable: segmentHealthIsAvailable,
            isAnalyzing: segHealth.isAnalyzing,
            progress: segHealth.progress
        )
    }

    /// Disable segment-health controls when either the active result or loaded file is averaged.
    private var segmentHealthIsAvailable: Bool {
        !epoching.isAveraged
            && epoching.epochedSignal?.isAveraged != true
            && recording.signal?.isAveraged != true
    }

    /// Expose physiological-channel visibility and the combined real/synthetic channel count.
    private var physioViewControls: PhysioViewControls {
        let realCount = recording.pnsSignal?.numberOfChannels ?? 0
        let total = realCount + syntheticPNSChannels.count
        return PhysioViewControls(
            showsPhysio: binding(recordingStore.physio, \.showsPhysioChannels),
            hasPhysio: total > 0,
            channelCount: total
        )
    }

    /// Expose channel-health actions through bindings to the shared channel store.
    private var channelHealthControls: ChannelHealthViewControls {
        ChannelHealthViewControls(
            showsHealth: Binding(
                get: { channels.showsHealth },
                set: { channels.showsHealth = $0 }
            ),
            detailsRequest: $chanHealth.detailsRequest,
            refreshRequest: Binding(
                get: { channels.healthRefreshToken },
                set: { channels.healthRefreshToken = $0 }
            ),
            settingsRequest: $channelGoodnessSettingsRequest,
            isAnalyzing: channels.isAnalyzingHealth,
            progress: channels.healthProgress
        )
    }

    /// Custom init so every domain VM can hold the SAME `RecordingStore` instance
    /// directly (RecordingStore direct-injection pass, REFACTOR.md) instead of
    /// reading channel/viewport state through WaveformView's forwarding
    /// properties. Properties not listed here keep their inline default values —
    /// Swift only requires explicit assignment for properties whose default
    /// needs to change (here, `store` must be the SAME instance across
    /// `recordingStore` and every VM, not each's own default `RecordingStore()`).
    init(
        recording: MFFRecording,
        userMarkers: [WaveformUserMarkerSignature],
        forkSeed: PendingWindowForks.Payload? = nil
    ) {
        self.recording = recording
        self.userMarkers = userMarkers
        self.forkSeed = forkSeed
        let store = RecordingStore()
        _recordingStore = State(initialValue: store)
        _ecg = State(wrappedValue: ECGDetectionViewModel(store: store))
        _bcg = State(wrappedValue: BCGDetectionViewModel(store: store))
        _artifactVM = State(wrappedValue: ArtifactViewModel(store: store))
        _template = State(wrappedValue: ArtifactTemplateViewModel(store: store))
        _saccadicSpike = State(wrappedValue: SaccadicSpikeViewModel(store: store))
        _corneoRetinal = State(wrappedValue: CorneoRetinalViewModel(store: store))
        _movementPCA = State(wrappedValue: MovementPCAViewModel(store: store))
        _muscleBSSCCA = State(wrappedValue: MuscleBSSCCAViewModel(store: store))
        _ica = State(wrappedValue: ICAViewModel(store: store))
        _epoching = State(wrappedValue: EpochingViewModel(store: store))
        _singleTrial = State(wrappedValue: SingleTrialAnalysisViewModel(store: store))
        _eegAnalysis = State(wrappedValue: EEGAnalysisViewModel(store: store))
        _rhythmicityExplorer = State(wrappedValue: RhythmicityExplorerViewModel(store: store))
        _filter = State(wrappedValue: FilterViewModel(store: store))
        _wavelet = State(wrappedValue: WaveletReductionViewModel(store: store))
        _wica = State(wrappedValue: WICAViewModel())
        _gradient = State(wrappedValue: GradientViewModel(store: store))
        _chanHealth = State(wrappedValue: ChannelHealthViewModel(store: store))
        _segHealth = State(wrappedValue: SegmentHealthViewModel(store: store))
        _waveletExplorer = State(wrappedValue: WaveletArtifactExplorerViewModel(store: store))
    }

    /// Build the recording window and attach its request and lifecycle handlers.
    var body: some View {
        installEventHandlers(on: bodyChrome)
    }

    /// Choose loading/error/data content and publish focused-window controls to the menu system.
    private var bodyChrome: some View {
        Group {
            if recording.isLoading {
                let progress = recording.loadProgress ?? 0
                VStack(spacing: 16) {
                    Text("Opening \(recording.packageName)…")
                        .font(.headline)

                    VStack(spacing: 6) {
                        ProgressView(value: progress, total: 1)
                            .progressViewStyle(.linear)
                            .frame(width: 320)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(recording.loadStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let loadDetailMessage = recording.loadDetailMessage {
                        Text(loadDetailMessage)
                            .font(.caption2.weight(.medium))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let rawSignal = recording.signal {
                // Processing pipeline: raw → gradient → BCG → ICA → filtering →
                // artifact cleaning → W-ICA → wavelet reduction → interpolation.
                // Missing or disabled optional results fall back to the prior stage.
                // `base` is what filtering builds on; `preArtifact` is the
                // reversible source used by Clean Artifacts.
                let base = ica.cleanedSignal ?? bcg.correctedSignal ?? gradient.correctedSignal ?? rawSignal
                let preArtifact = filter.output ?? base
                let processed = artifactVM.cleaningIsEnabled ? (artifactVM.cleanedSignal ?? preArtifact) : preArtifact
                // Wavelet reduction stage: computed from `processed`, applied
                // before interpolation. Toggleable and revertible like cleaning.
                let wicaStage = wica.isEnabled && wica.outputInputRevision == processed.dataRevision
                    ? (wica.cleanedSignal ?? processed)
                    : processed
                let waveletStage = wavelet.isEnabled ? (wavelet.reducedSignal ?? wicaStage) : wicaStage
                // `content(...)` is called from exactly ONE call site — not
                // branched on `interpolationSnapshot.isEmpty` — because an
                // if/else here would be a structural-identity change the
                // moment the user interpolates their first channel: SwiftUI
                // would tear down and remount the whole subtree, causing its
                // `.task(id: channelHealthSignature(...))` below to fire as a
                // fresh mount (wiping ALL channel health results) while its
                // `.onChange(of: channels.interpolated.keys.sorted())` (meant
                // to selectively patch just the interpolated channel) would
                // NOT fire, since a fresh mount has no prior value to diff
                // against. See recomputeChannelHealthForInterpolation.
                let interpolationSnapshot = channels.interpolationSnapshot
                let resolutionKey: InterpolatedSignalResolver.Key? = interpolationSnapshot.isEmpty
                    ? nil
                    : recordingStore.interpolatedSignalResolver.key(for: waveletStage, snapshot: interpolationSnapshot)
                let continuousSignal: MFFSignalData = {
                    guard let resolutionKey else { return waveletStage }
                    return recordingStore.interpolatedSignalResolver.cachedSignal(for: resolutionKey)
                        ?? recordingStore.interpolatedSignalResolver.displaySignal(
                            whileResolving: resolutionKey,
                            fallback: waveletStage
                        )
                }()
                content(
                    for: epoching.epochedSignal ?? continuousSignal,
                    base: base,
                    cleaningBase: preArtifact,
                    wicaInput: processed,
                    waveletInput: wicaStage,
                    continuousSignal: continuousSignal
                )
                .task(id: resolutionKey) {
                    guard let resolutionKey else { return }
                    if recordingStore.interpolatedSignalResolver.cachedSignal(for: resolutionKey) == nil {
                        await recordingStore.interpolatedSignalResolver.resolve(
                            signal: waveletStage,
                            snapshot: interpolationSnapshot
                        )
                    }
                }
            } else {
                ContentUnavailableView(
                    "Couldn't Read Recording",
                    systemImage: "waveform.slash",
                    description: Text(recording.loadError ?? "This file is not a readable MFF package.")
                )
            }
        }
        .navigationTitle(recording.packageName)
        .background { decisionMatrixPanelHost }
        .focusedSceneValue(\.channelModel, channels)
        .focusedSceneValue(\.displayChannelsControls, displayChannelsControls)
        .focusedSceneValue(\.channelLabelMetricsExportRequest, $channelLabelMetricsExportRequest)
        .focusedSceneValue(\.artifactMenuControls, artifactMenuControls)
        .focusedSceneValue(\.icaDebugReportRequest, $ica.debugReportRequest)
        .focusedSceneValue(\.resetToOriginalRequest, $resetToOriginalRequest)
        .focusedSceneValue(\.psaViewControls, psaControls)
        .focusedSceneValue(\.segmentHealthViewControls, segmentHealthControls)
        .focusedSceneValue(\.channelHealthViewControls, channelHealthControls)
        .focusedSceneValue(\.mffExportRequest, $mffExportRequest)
        .focusedSceneValue(\.copyProcessingRequest, $copyProcessingRequest)
        .focusedSceneValue(\.datasetInfoRequest, $datasetInfoRequest)
        .focusedSceneValue(\.importPhysioRequest, $importPhysioRequest)
        .focusedSceneValue(\.physioViewControls, physioViewControls)
        .focusedSceneValue(\.historyTransportActions, historyTransportActions)
    }

    /// ⌘Z / ⇧⌘Z for this window — see `HistoryTransportCommands`.
    ///
    /// The names come from the nodes themselves, so the menu says "Undo Filter"
    /// rather than a bare "Undo": stepping back is navigation to the parent
    /// node, and naming the step it leaves is the difference between a menu item
    /// the operator can predict and one they have to try.
    var historyTransportActions: HistoryTransportActions {
        let model = recordingStore.processingHistory
        return HistoryTransportActions(
            undoStepName: model.stepBackTarget == nil
                ? nil
                : model.history.current.displayLabel,
            redoStepName: model.stepForwardTarget
                .flatMap { model.history.node($0)?.displayLabel },
            stepBack: { stepHistoryBack() },
            stepForward: { stepHistoryForward() }
        )
    }

    /// Split out of `body` (and further split below) so each modifier chain stays
    /// small enough for the Swift type-checker.
    private func installEventHandlers(on content: some View) -> some View {
        installEpochAndLifecycleHandlers(on: installRequestHandlers(on: content))
    }

    /// Runs `action` after the current SwiftUI update finishes.
    ///
    /// Menu commands arrive here as `@State` request counters, so their
    /// `.onChange` handlers run *inside* SwiftUI's update — which AppKit performs
    /// within a CoreAnimation transaction commit. `NSSavePanel`/`NSOpenPanel`
    /// refuse to run there:
    ///
    ///     Suppressing invocation of -[NSApplication runModalForWindow:].
    ///     … cannot run inside a transaction begin/commit pair …
    ///
    /// The panel silently never appears — intermittently, because it depends on
    /// whether the command lands mid-transaction. Hopping to the next main-queue
    /// turn guarantees the commit has finished. (Same reason the ICA sheet is
    /// opened via `DispatchQueue.main.async` in `content(for:)`.)
    private func afterCurrentTransaction(_ action: @escaping () -> Void) {
        DispatchQueue.main.async(execute: action)
    }

    /// Translate request-counter changes into actions and reset interpolation caches when repairs are removed.
    private func installRequestHandlers(on content: some View) -> some View {
        content
        .onChange(of: resetToOriginalRequest) { _, _ in
            resetToOriginalData()
        }
        .onChange(of: mffExportRequest) { _, _ in
            afterCurrentTransaction { exportCurrentSignalToMFF() }
        }
        .onChange(of: copyProcessingRequest) { _, _ in
            afterCurrentTransaction { importProcessingFromOtherFile() }
        }
        .onChange(of: datasetInfoRequest) { _, _ in
            showsDatasetInfo = true
        }
        .onChange(of: importPhysioRequest) { _, _ in
            showsPhysioImportSheet = true
        }
        .onChange(of: channelLabelMetricsExportRequest) { _, _ in
            afterCurrentTransaction { saveChannelLabelMetricsJSON() }
        }
        .onChange(of: segHealth.detailsRequest) { _, _ in
            guard segmentHealthIsAvailable else {
                segHealth.clearAnalysis(hide: true, clearLabels: false)
                return
            }
            segHealth.shows = true
            segHealth.showsDetails = true
        }
        .onChange(of: chanHealth.detailsRequest) { _, _ in
            chanHealth.showsDetails = true
        }
        .onChange(of: channelGoodnessSettingsRequest) { _, _ in
            showsChannelGoodnessSettings = true
        }
        .onChange(of: channels.interpolationRevision) { _, _ in
            // Once the final interpolation is removed the resolver is bypassed;
            // release its retained derived signal instead of keeping it for the
            // lifetime of the recording window.
            if channels.interpolated.isEmpty {
                recordingStore.interpolatedSignalResolver.reset()
            }
        }
    }

    /// Attach epoch-display updates, initial loading and teardown to the view’s lifecycle.
    private func installEpochAndLifecycleHandlers(on content: some View) -> some View {
        content
        .onChange(of: template.deletionRequest) { _, artifactID in
            guard let artifactID else { return }
            deleteDefinedArtifact(id: artifactID)
            template.deletionRequest = nil
        }
        .onChange(of: template.deleteAllRequest) { _, _ in
            deleteAllDefinedArtifacts()
        }
        .onChange(of: epoching.baselineCorrected) { _, _ in
            refreshEpochDisplay()
        }
        .onChange(of: epoching.averageReference) { _, _ in
            refreshEpochDisplay()
        }
        .onChange(of: epoching.showsButterflyPlot) { _, _ in
            if !epoching.showsButterflyPlot, !epoching.showsOverlaidCategories {
                epoching.butterflyTopomapRelativeSample = nil
            }
        }
        .onChange(of: epoching.showsOverlaidCategories) { _, _ in
            if !epoching.showsButterflyPlot, !epoching.showsOverlaidCategories {
                epoching.butterflyTopomapRelativeSample = nil
            }
        }
        .onChange(of: ica.debugReportRequest) { _, _ in
            copyICADebugReportToPasteboard()
        }
        .task {
            await loadRecordingIfNeeded()
        }
        .onAppear {
            installOptionKeyMonitor()
        }
        .onDisappear {
            tearDownRecordingSessionForClose()
        }
    }

    /// Load the recording, initialize display/history context and then apply any fork or batch request.
    private func loadRecordingIfNeeded() async {
        await recording.loadIfNeeded()
        if electrodeGeometry == nil {
            electrodeGeometry = recording.electrodeGeometry
        }
        publishChannelSetContext()
        seedPhysioPolarityDefaultsIfNeeded()
        seedDisplayScaleDefaults()
        seedProcessingHistoryFromDisk()
        adoptOnDiskEpochsIfPresent()
        applyForkSeed()
        autoStartBatchIfNeeded()
    }

    /// Publishes this window's electrode layout to `ChannelSetStore`, the
    /// single-instance Channel Sets editor's data source.
    ///
    /// The call sites write directly rather than routing through
    /// `@FocusedValue`/`.commands` — a `ChannelSetFocusMirror` living inside
    /// `.commands` was tried first (2026-08-15) and found broken by manual
    /// test: the editor read "no sensor layout available" even with a
    /// recording open, most likely because an invisible, zero-size view
    /// mounted purely for a `.onChange` side effect does not reliably get
    /// re-evaluated the way a real, visible command button does — unverified
    /// beyond that it did not work. This is deliberately the older, plainer
    /// mechanism instead: call sites write directly, on load
    /// (`loadRecordingIfNeeded`), on a channel-role edit
    /// (`finishChannelRoleEdit`), and on this window becoming main
    /// (`WindowAccessor`'s `onBecomeMain`, wired from `ContentView`) — the
    /// last one is what makes the editor follow *focus* rather than *load
    /// order* across multiple recording windows, which is the actual
    /// multi-window requirement; the first two are what make it correct
    /// within one window regardless of focus.
    func publishChannelSetContext() {
        let channelsSignal = recordingStore.channelsWindowSignal ?? recording.signal
        ChannelSetStore.shared.activeSensorLayout = recording.sensorLayout?
            .includingReference(forChannelCount: channelsSignal?.data.count ?? 0)
        ChannelSetStore.shared.activeChannelNames = channelsSignal?.channelNames
        ChannelSetStore.shared.activeIsMFFSource = recording.packageURL.pathExtension.lowercased() == "mff"
        let channelModel = channels
        ChannelsWindowModel.shared.publishRecording(
            id: recording.id,
            name: recording.packageName,
            signal: channelsSignal,
            acquisitionSignal: recording.signal,
            layout: recording.sensorLayout,
            geometry: recording.electrodeGeometry,
            channelNames: channelsSignal?.channelNames,
            healthResults: channelModel.healthResults,
            isAnalyzingHealth: channelModel.isAnalyzingHealth,
            healthProgress: channelModel.healthProgress,
            refreshHealth: { [weak channelModel] in
                channelModel?.showsHealth = true
                channelModel?.healthRefreshToken += 1
            },
            runHealthWavelets: { [weak channelModel] in
                channelModel?.healthWaveletToken += 1
            },
            importLocations: { value in
                try applyEEGLocationOverride(value)
            }
        )
    }

    /// Updates this recording's registered diagnostics without making it the
    /// active context when another recording window currently has focus.
    func publishChannelsWindowLiveContext(signal: MFFSignalData) {
        recordingStore.channelsWindowSignal = signal
        ChannelsWindowModel.shared.updateActiveRecording(
            id: recording.id,
            signal: signal,
            healthResults: channels.healthResults,
            isAnalyzingHealth: channels.isAnalyzingHealth,
            healthProgress: channels.healthProgress
        )
        publishComparisonContext(signal: signal)
    }

    /// Publishes what another window's compare sheet needs to know about this
    /// one: its identity, its place in the fork relation, and the signal it is
    /// currently showing.
    ///
    /// Shares `publishChannelsWindowLiveContext`'s call sites deliberately —
    /// those already fire on exactly the changes that make a comparison stale
    /// (a new signal revision, new health results), and the registry drops a
    /// publish whose snapshot is unchanged.
    func publishComparisonContext(signal: MFFSignalData) {
        let history = recordingStore.processingHistory
        let lineage = history.history.currentPath.compactMap { $0.step?.operation }
        let summary = lineage.isEmpty
            ? "raw"
            : lineage.suffix(3).map { ReplayStepDisplay.label(for: $0) }.joined(separator: " → ")
        let segmentScores = segHealth.analysis?.results.map(\.goodPercentage) ?? []
        WindowComparisonRegistry.shared.publish(ComparableWindow(
            id: recording.id,
            groupID: comparisonGroupID,
            packageName: recording.packageName,
            packageURL: recording.packageURL,
            currentNode: history.history.currentID.short,
            lineageSummary: summary,
            forkedFromNode: comparisonForkedFromNode,
            signal: signal,
            badChannelCount: channels.bad.count,
            interpolatedChannelCount: channels.interpolated.count,
            segmentHealthMeanGood: segmentScores.isEmpty
                ? nil
                : Int((Double(segmentScores.reduce(0, +)) / Double(segmentScores.count)).rounded()),
            artifactsAssessed: artifactVM.hasAssessedArtifacts
                || !template.definedArtifacts.isEmpty
                || !artifactVM.events.isEmpty
        ))
    }

    /// Applies a fork's captured state on top of ordinary load-time seeding —
    /// see `PendingWindowForks` and REWIND.md "Forking to a new window".
    /// Deliberately runs *after* `seedProcessingHistoryFromDisk()` and
    /// `adoptOnDiskEpochsIfPresent()`, not instead of them: this window opened
    /// the same file fresh, so that ordinary seeding runs and is harmlessly
    /// redundant (same eva.xml), and this call is what makes the fork's
    /// full — possibly live-edited — history and live pipeline state win over
    /// it rather than a race depending on call order.
    ///
    /// `PipelineSnapshotting.restore` is the exact call ordinary history
    /// navigation already uses — a fork is "restore this snapshot," just into
    /// a freshly-constructed set of view models instead of this window's own.
    ///
    /// Also replays `restoreStageSettings(along:)` — the other half of what
    /// ordinary `navigateHistory(to:)` does, and the piece missing here until
    /// 2026-08-16. Without it, every stage's view-model *parameters* (ICA
    /// component count, filter cutoffs, …) were left at fresh construction
    /// defaults rather than the forked node's own recorded values, because
    /// `PipelineSnapshotting.restore` only ever restores stage *outputs* by
    /// design (see its own header). A forked window's ICA panel then showed
    /// `ProcessingDefaults.icaComponentCount` (20) instead of whatever the
    /// forked node actually used (10, in the manual test that caught this) —
    /// and content-addressing means re-deriving with the *wrong* parameters
    /// doesn't land back on the existing node, it forks a genuinely new one,
    /// which is what the reported "duplicate steps" (an extra ICA + filter
    /// node appended after the fork point) actually were.
    private func applyForkSeed() {
        guard let forkSeed else { return }
        if let locations = forkSeed.locationOverride {
            try? recording.applyLocationOverride(locations)
            electrodeGeometry = recording.electrodeGeometry
        }
        // A fork continues the source window's experiment, so it joins its
        // comparison group rather than starting one (ROADMAP RW-1 item 10).
        comparisonGroupID = forkSeed.comparisonGroupID
        comparisonForkedFromNode = forkSeed.forkedFromNode
        recordingStore.processingHistory.seedFork(forkSeed.historySeed)
        recordingStore.channels = forkSeed.channels
        PipelineSnapshotting.restore(
            forkSeed.liveSnapshot,
            store: recordingStore, gradient: gradient, bcg: bcg, ica: ica,
            filter: filter, wavelet: wavelet, artifactVM: artifactVM, template: template,
            segHealth: segHealth, epoching: epoching
        )
        restoreStageSettings(along: recordingStore.processingHistory.history.currentPath)
    }

    /// Seeds the history rail with what `eva.xml` says already happened to this
    /// file, so a processed recording does not read as "raw" the moment it
    /// opens.
    ///
    /// `currentProcessingChainSignature`-driven recording (`recordProcessingHistory`)
    /// only ever sees *this session's* pipeline view models, which start empty —
    /// it has no way to know a previously-applied filter or interpolation is
    /// already baked into the loaded samples. The package's own `eva.xml` does
    /// know, so this reads it back with the matching reader
    /// (`EVAProcessingScriptXML.read`) and hands the steps to
    /// `RecordingHistoryModel.seedOnDiskPrefix`, which every future `record()`
    /// call folds in ahead of whatever this session does. See that method for
    /// why the nodes it creates are shown but not navigable.
    ///
    /// Reads ICA and trial-exclusion payload digests to distinguish histories
    /// whose step parameters match but whose payloads differ. Artifact cleaning’s step
    /// parameters are already sufficient on their own, live or on disk.
    private func seedProcessingHistoryFromDisk() {
        guard let script = EVAProcessingScriptXML.read(fromPackage: recording.packageURL),
              !script.steps.isEmpty else { return }
        var payloadDigests: [EVAProcessingStep.Operation: String] = [:]
        if script.steps.contains(where: { $0.operation == .icaClean }),
           let payload = ICAReplayPayload.read(fromPackage: recording.packageURL) {
            payloadDigests[.icaClean] = EVAHistory.digest([
                payload.replayIdentityBytes.base64EncodedString()
            ])
        }
        // The committed reviewed exclusion this package already carries. Taken
        // as the last such step: a file records one current-state exclusion,
        // the way `eva.xml` records one current-state everything else.
        if let step = script.steps.last(where: { $0.operation == .trialExclusion }) {
            epoching.committedTrialExclusion = step
            payloadDigests[.trialExclusion] = EVAHistory.digest([
                step.trialExclusionIdentityBytes.base64EncodedString()
            ])
        }
        recordingStore.processingHistory.seedOnDiskPrefix(
            recordingKey: recording.packageName,
            steps: script.steps,
            payloadDigests: payloadDigests
        )
        // The tip is what is actually on screen right now — the loaded signal,
        // with every pipeline view model still empty — so it is free to mark
        // instant. Matches what `recordProcessingHistory()` does after every
        // live `record()`: capture immediately follows adopt.
        recordingStore.processingHistory.storeSnapshot(capturePipelineSnapshot())

        // Does what this package carries agree with what it says happened? The
        // answer goes into the status history rather than into an alert: it is
        // a note about the file, not a reason to refuse it. See
        // `PayloadConsistency` (ROADMAP RW-1 item 4).
        let findings = PayloadConsistency.findings(
            script: script,
            hasICAPayload: ICAReplayPayload.read(fromPackage: recording.packageURL) != nil,
            hasArtifactPayload: ArtifactReplayPayload.read(fromPackage: recording.packageURL) != nil
        )
        // Only the impossible direction is surfaced here. A step whose payload
        // is absent is ordinary — every package written before the sidecar
        // existed is in that state, and the batch config pane already says the
        // step will not re-apply. A payload with no step is the one nobody can
        // explain.
        let unexplained = findings.first { finding in
            if case .payloadWithoutStep = finding { return true }
            return false
        }
        if let unexplained {
            channelStatusMessage = unexplained.message
            channelStatusIsError = true
        }
    }

    /// Puts the newly-opened recording at the preferred sensitivity and sweep
    /// speed from Settings.
    ///
    /// Converted here rather than stored as raw scales, because the sweep
    /// conversion needs *this file's* sampling rate: the decimation stride is an
    /// integer, so a stored `timeScale` would mean a different physical speed in
    /// a 250 Hz file than in a 1000 Hz one. See
    /// `WaveformScaleUnits.pointsPerSecond`.
    ///
    /// Only on load, never on a settings change — the preference is a starting
    /// point, and yanking the view out from under someone who has since adjusted
    /// the sliders would be worse than useless. Clamped to the sliders' ranges so
    /// a preference outside them lands at the edge rather than somewhere the
    /// controls cannot represent.
    private func seedDisplayScaleDefaults() {
        guard !hasSeededDisplayScale else { return }
        hasSeededDisplayScale = true
        setSensitivity(defaultSensitivityPreference)
        timeScale = clampedTimeScale(
            WaveformScaleUnits.timeScale(
                forMillimetersPerSecond: defaultSweepPreference,
                samplingRate: scaleUnitsSamplingRate
            )
        )
    }

    /// Honor each PNS sensor's own `<positiveUp>` convention as the initial
    /// polarity (channels marked negative-up start flipped), instead of
    /// drawing every physio trace positive-up like EEG. Seeding is skipped if
    /// any channel is already flipped; an empty set is the only guard here,
    /// not a separate record of which controls the user has touched.
    private func seedPhysioPolarityDefaultsIfNeeded() {
        guard physioFlippedPolarity.isEmpty,
              let flags = recording.pnsSignal?.positiveUpFlags else { return }
        for (index, positiveUp) in flags.enumerated() where !positiveUp {
            physioFlippedPolarity.insert(index)
        }
    }

    /// When a Batch run swaps this file in, auto-configure the replay from the
    /// shared batch config and start it (once). Load failures are reported so the
    /// batch advances past a bad file.
    private func autoStartBatchIfNeeded() {
        guard batch.isActive, !batchStarted, batch.matches(recording: recording) else { return }
        guard let signal = recording.signal else {
            batch.completeCurrent(.failed(recording.loadError ?? "Could not load recording."))
            return
        }
        guard let script = batch.script else { return }
        batchStarted = true
        // Compatibility pre-flight per file: a step compatible with most batch
        // files may not be with this one (e.g. missing TR markers), so it's
        // re-checked here even though the batch template already chose which
        // steps to include.
        replay.configure(
            fromBatch: batch, script: script, signal: signal,
            availability: currentReplayPayloadAvailability()
        )
        batch.setStatus(.processing)
        startInteractiveReplay()
    }

    /// When the opened file was segmented or category-averaged by other software,
    /// the reader supplies segment metadata on the loaded signal. Surface it through the same
    /// state the in-app PSA pipeline uses, so the recording displays as discrete
    /// epochs (with stimulus-locked markers) instead of a misleading continuous
    /// strip with out-of-place events.
    private func adoptOnDiskEpochsIfPresent() {
        guard epoching.epochedSignal == nil else { return }
        applyFileTypeInterpretation()
    }

    /// The file kind EVA is working with: the user's session override if they set
    /// one in Dataset Info, otherwise what the reader detected.
    var effectiveFileType: MFFFileType? {
        recordingStore.fileTypeOverride ?? recording.signal?.detectedFileType
    }

    /// Sets (or clears, with `nil`) the session override and re-interprets the
    /// recording accordingly.
    func setFileTypeOverride(_ type: MFFFileType?) {
        recordingStore.fileTypeOverride = type
        applyFileTypeInterpretation()
    }

    /// Brings the epoch state in line with `effectiveFileType`.
    ///
    /// Used both on load and when the user corrects the type by hand, so the
    /// override is a real escape hatch rather than a relabelling: choosing
    /// "Averaged" on a package EVA misread actually enables the averaged
    /// workspace, butterfly plots, and the rest.
    func applyFileTypeInterpretation() {
        guard let signal = recording.signal else { return }
        let type = effectiveFileType ?? .continuous

        guard type != .continuous else {
            // Treat as a continuous strip: drop any adopted on-disk epochs.
            epoching.epochedSignal = nil
            epoching.epochSegments = []
            epoching.isAveraged = false
            segmentedEpochSignal = nil
            segmentedEpochSegments = []
            epoching.statusMessage = nil
            return
        }

        guard !signal.epochSegments.isEmpty else {
            // Nothing on disk to adopt — say so rather than silently doing nothing.
            epoching.statusMessage = "This package has no epoch/category structure to read as \(type.displayName.lowercased())."
            return
        }

        let averaged = (type == .averaged || type == .grandAverage)
        segmentedEpochSignal = signal
        segmentedEpochSegments = signal.epochSegments
        epoching.epochedSignal = signal
        epoching.epochSegments = signal.epochSegments
        epoching.isAveraged = averaged
        epoching.statusMessage = averaged
            ? "Loaded \(signal.epochSegments.count) averaged categories"
            : "Loaded \(signal.epochSegments.count) epochs"
    }

    /// Markers the user has created for *this* recording, surfaced as events.
    /// `userMarkers` is already filtered to this recording by the container.
    var userMarkerEvents: [MFFEvent] {
        userMarkers.map { marker in
            MFFEvent(
                id: "user-marker-\(marker.idHash)",
                code: marker.note.isEmpty ? "Marker" : marker.note,
                beginTimeSeconds: marker.timeSeconds,
                rawBeginTime: "",
                sourceFile: "User Markers"
            )
        }
    }

    /// The signal's own events plus user markers and generated in-memory artifact events, time-sorted.
    func displayedEvents(
        for signal: MFFSignalData,
        includeContinuousOverlays: Bool = true,
        includeArtifactOverlays: Bool = true,
        mapContinuousOverlaysIntoEpochs: Bool = false
    ) -> [MFFEvent] {
        guard includeContinuousOverlays else {
            return signal.events.sorted { $0.beginTimeSeconds < $1.beginTimeSeconds }
        }

        let overlays = mapContinuousOverlaysIntoEpochs
            ? epochedContinuousOverlayEvents(for: signal, includeArtifactOverlays: includeArtifactOverlays)
            : continuousOverlayEventsForDisplay(includeArtifactOverlays: includeArtifactOverlays)
        return (signal.events + overlays).sorted { $0.beginTimeSeconds < $1.beginTimeSeconds }
    }

    /// Describe event-display inputs with a lightweight cache key, including overlay revisions.
    /// Some collections use count and selected IDs rather than hashing every item.
    private func displayedEventsCacheKey(
        for signal: MFFSignalData,
        includeContinuousOverlays: Bool,
        includeArtifactOverlays: Bool,
        mapContinuousOverlaysIntoEpochs: Bool
    ) -> WaveformDisplayedEventsCache.Key {
        WaveformDisplayedEventsCache.Key(
            signalURLPath: signal.signalURL.path,
            signalType: signal.signalType,
            signalEvents: EventTrackEventSignature(events: signal.events),
            userMarkers: userMarkers,
            artifactEvents: EventTrackEventSignature(
                events: artifactVM.events
                    + (corneoRetinal.result?.blinkEvents ?? [])
                    + muscleBSSCCA.detectedEvents
            ),
            definedArtifacts: template.definedArtifacts.map {
                WaveformDefinedArtifactSignature(
                    id: $0.id,
                    events: EventTrackEventSignature(
                        events: $0.isCorneoRetinalDefinition
                            ? ($0.corneoRetinalBlinkEvents ?? [])
                            : $0.events
                    )
                )
            },
            epochSegments: WaveformEpochSegmentSignature(segments: epoching.epochSegments),
            includeContinuousOverlays: includeContinuousOverlays,
            includeArtifactOverlays: includeArtifactOverlays,
            mapContinuousOverlaysIntoEpochs: mapContinuousOverlaysIntoEpochs
        )
    }

    /// Rebuild the displayed-event cache only when its input key changes.
    private func refreshDisplayedEventsCache(
        for signal: MFFSignalData,
        includeContinuousOverlays: Bool,
        includeArtifactOverlays: Bool,
        mapContinuousOverlaysIntoEpochs: Bool,
        key: WaveformDisplayedEventsCache.Key
    ) {
        guard displayedEventsCache.key != key else { return }
        displayedEventsCache = WaveformDisplayedEventsCache(
            key: key,
            events: displayedEvents(
                for: signal,
                includeContinuousOverlays: includeContinuousOverlays,
                includeArtifactOverlays: includeArtifactOverlays,
                mapContinuousOverlaysIntoEpochs: mapContinuousOverlaysIntoEpochs
            )
        )
    }

    /// Collect continuous-time user markers and optional artifact overlays, removing repeated IDs.
    private func continuousOverlayEventsForDisplay(includeArtifactOverlays: Bool = true) -> [MFFEvent] {
        var events = userMarkerEvents
        var seenIDs = Set(events.map(\.id))

        guard includeArtifactOverlays else { return events }

        for event in definedArtifactDisplayEventList() where seenIDs.insert(event.id).inserted {
            events.append(event)
        }
        for event in corneoRetinal.result?.blinkEvents ?? [] where seenIDs.insert(event.id).inserted {
            events.append(event)
        }
        for event in muscleBSSCCA.detectedEvents where seenIDs.insert(event.id).inserted {
            events.append(event)
        }
        for event in artifactVM.events where seenIDs.insert(event.id).inserted {
            events.append(event)
        }

        return events
    }

    /// Project continuous overlay events into each displayed epoch using the shared event mapper.
    private func epochedContinuousOverlayEvents(
        for signal: MFFSignalData,
        includeArtifactOverlays: Bool = true
    ) -> [MFFEvent] {
        guard epoching.epochedSignal != nil,
              signal.samplingRate > 0,
              !epoching.epochSegments.isEmpty else {
            return []
        }

        return continuousOverlayEventsForDisplay(includeArtifactOverlays: includeArtifactOverlays)
            .flatMap { event in
                let overlapWindowSeconds = overlayWindowSeconds(for: event)
                return epoching.epochSegments.compactMap { segment in
                    EpochedOverlayEventMapper.map(
                        event,
                        into: segment,
                        samplingRate: signal.samplingRate,
                        overlapWindowSeconds: overlapWindowSeconds
                    )
                }
            }
            .sorted { $0.beginTimeSeconds < $1.beginTimeSeconds }
    }

    /// Matches Segment Health's artifact windows so every epoch reported as
    /// containing a defined/detected artifact also receives a visible flag.
    private func overlayWindowSeconds(for event: MFFEvent) -> Double? {
        let defaultWindowSeconds = 0.25
        if let artifact = template.definedArtifacts.first(where: { artifact in
            let events = artifact.isCorneoRetinalDefinition
                ? (artifact.corneoRetinalBlinkEvents ?? [])
                : artifact.events
            return events.contains { $0.id == event.id }
        }) {
            return artifact.isCorneoRetinalDefinition
                ? max(event.durationSeconds ?? 0, defaultWindowSeconds)
                : max(artifact.windowSizeSeconds, defaultWindowSeconds)
        }
        if corneoRetinal.result?.blinkEvents.contains(where: { $0.id == event.id }) == true {
            return max(event.durationSeconds ?? 0, defaultWindowSeconds)
        }
        if muscleBSSCCA.detectedEvents.contains(where: { $0.id == event.id }) {
            return max(event.durationSeconds ?? 0, defaultWindowSeconds)
        }
        if artifactVM.events.contains(where: { $0.id == event.id }) {
            return defaultWindowSeconds
        }
        return nil
    }

    @ViewBuilder
    /// Compose the toolbar and workspace, then attach sheets, analysis refreshes and history updates.
    private func content(
        for signal: MFFSignalData,
        base: MFFSignalData,
        cleaningBase: MFFSignalData,
        wicaInput: MFFSignalData,
        waveletInput: MFFSignalData,
        continuousSignal: MFFSignalData
    ) -> some View {
        let isShowingEpochs = epoching.epochedSignal != nil
        let includeArtifactOverlays = !epoching.isAveraged
        let eventCacheKey = displayedEventsCacheKey(
            for: signal,
            includeContinuousOverlays: true,
            includeArtifactOverlays: includeArtifactOverlays,
            mapContinuousOverlaysIntoEpochs: isShowingEpochs
        )
        let events = displayedEventsCache.key == eventCacheKey
            ? displayedEventsCache.events
            : displayedEvents(
                for: signal,
                includeContinuousOverlays: true,
                includeArtifactOverlays: includeArtifactOverlays,
                mapContinuousOverlaysIntoEpochs: isShowingEpochs
            )
        let displayMode = epoching.isAveraged ? epoching.averagedDisplayMode : .waveform

        VStack(spacing: 0) {
            // Full-width button bar — side panels below must not shrink it.
            if displayMode == .averages {
                averagesToolbar(for: signal)
            } else {
                controls(for: signal, base: base, wicaInput: wicaInput, waveletInput: waveletInput, continuousSignal: continuousSignal)
            }

            Rectangle()
                .fill(Color.orange.opacity(0.85))
                .frame(height: 1)
                .accessibilityHidden(true)

            workspaceContent(
                displayMode: displayMode,
                signal: signal,
                events: events,
                eventsKey: eventCacheKey,
                isShowingEpochs: isShowingEpochs
            )
            .animation(.easeInOut(duration: 0.16), value: displayMode)
        }
        .onAppear {
            refreshDisplayedEventsCache(
                for: signal,
                includeContinuousOverlays: true,
                includeArtifactOverlays: includeArtifactOverlays,
                mapContinuousOverlaysIntoEpochs: isShowingEpochs,
                key: eventCacheKey
            )
        }
        .onChange(of: eventCacheKey) { _, newKey in
            refreshDisplayedEventsCache(
                for: signal,
                includeContinuousOverlays: true,
                includeArtifactOverlays: includeArtifactOverlays,
                mapContinuousOverlaysIntoEpochs: isShowingEpochs,
                key: newKey
            )
        }
        // REWIND work item 1: fold the chain into the history tree when it moves.
        // Keyed on a signature of stage outputs rather than run per body pass —
        // see `WaveformHistoryRail.swift` for why that is both cheap and correct.
        .onChange(of: processingChainSignature, initial: true) { _, _ in
            recordProcessingHistory()
        }
        // A PCA-S refusal changes no signal, so the signature above stays put.
        // Its own trigger mints the recorded-refusal node one step back.
        .onChange(of: bcg.surrogateRefusalToken) { _, _ in
            mintPendingRefusal()
        }
        // B3: one `.sheet(item:)` in place of 18 chained `.sheet(isPresented:)`.
        // Presentation is still driven by the same per-VM booleans — they are
        // derived into `activeSheet` rather than each owning a modifier. See
        // `WaveformSheetHost.swift` for why the chain was the measured cost.
        .sheet(item: activeSheetBinding) { sheet in
            sheetContent(
                sheet,
                base: base,
                cleaningBase: cleaningBase,
                wicaInput: wicaInput,
                waveletInput: waveletInput,
                continuousSignal: continuousSignal
            )
        }
        .overlay(alignment: .top) { replayBanner() }
        .overlay(alignment: .top) { reDerivingBanner }
        .task(id: artifactDetectionRequestID(for: continuousSignal) + "|\(cleaningBase.dataRevision)") {
            await updateArtifactEvents(for: continuousSignal, cleaningSignal: cleaningBase)
        }
        .task(id: channelHealthSignature(for: continuousSignal)) {
            // A major state change (new filter/gradient/ICA/artifact
            // repair/interpolation) changes the signature and resets the
            // badges. Health otherwise remains demand-driven in the waveform;
            // opening the Channels utility window now supplies that demand
            // automatically for its active signal.
            resetChannelHealthForStateChange()
        }
        .onChange(of: chanHealth.detailsRequest) { _, _ in
            // Opening the details sheet runs health if it hasn't been yet.
            runChannelHealthOnDemand(for: continuousSignal)
        }
        .onChange(of: channels.healthWaveletToken) { _, _ in
            runWaveletChannelGoodness(for: continuousSignal)
        }
        .onChange(of: channels.healthRefreshToken) { _, _ in
            // Menu "Run / Refresh Channel Health" forces a recompute.
            runChannelHealthOnDemand(for: continuousSignal, force: true)
        }
        .onChange(of: channels.interpolated.keys.sorted()) { oldKeys, newKeys in
            // Interpolating (or un-interpolating) a channel updates only that
            // channel's badge; the rest of the run is preserved.
            recomputeChannelHealthForInterpolation(oldKeys: oldKeys, newKeys: newKeys, signal: continuousSignal)
        }
        .onChange(of: continuousSignal.dataRevision, initial: true) { _, _ in
            publishChannelsWindowLiveContext(signal: continuousSignal)
        }
        .onChange(of: channels.healthResults, initial: true) { _, _ in
            publishChannelsWindowLiveContext(signal: continuousSignal)
        }
        .onChange(of: channels.isAnalyzingHealth) { _, _ in
            publishChannelsWindowLiveContext(signal: continuousSignal)
        }
        .onChange(of: channels.healthProgress) { _, _ in
            publishChannelsWindowLiveContext(signal: continuousSignal)
        }
        .task(id: segmentHealthRequestID(for: signal)) {
            refreshSegmentHealthIfNeeded(for: signal)
        }
    }

    @ViewBuilder
    /// Arrange waveform, events and optional analysis panels for the current signal.
    private func waveformWorkspace(
        for signal: MFFSignalData,
        events: [MFFEvent],
        eventsKey: WaveformDisplayedEventsCache.Key,
        isShowingEpochs: Bool
    ) -> some View {
        HStack(spacing: 0) {
            // The processing history is *not* a panel here. It lives in the
            // status popover's History tab (`ProcessingStatusPopover.swift`), so
            // it costs no waveform width — see that file for the reasoning.
            waveformArea(for: signal, events: events, isShowingEpochs: isShowingEpochs)

            if showsEventsPanel {
                Divider()
                // B2/C1: a standalone `Equatable` view, so unrelated state
                // changes (drag ticks, progress ticks) no longer re-run this
                // body — which is why its derived lists need no cache.
                EventsPanelView(
                    events: events,
                    eventsKey: eventsKey,
                    selectedEventCodes: selectedEventCodes,
                    selectedEventID: selectedEventID,
                    onSelectEvent: { jumpToEvent($0, in: signal) },
                    onToggleCode: { toggleEventCode($0) },
                    onClearCodes: { selectedEventCodes.removeAll() },
                    onClose: { showsEventsPanel = false }
                )
                .equatable()
                .frame(width: eventsPanelWidth)
                .background(Color(nsColor: .windowBackgroundColor))
            }

            if epoching.showsButterflyPlot, epoching.isAveraged {
                Divider()
                butterflyPanel(for: signal)
                    .frame(width: butterflyPanelWidth)
                    .background(Color(nsColor: .windowBackgroundColor))
            }

            if epoching.showsOverlaidCategories, epoching.isAveraged {
                Divider()
                overlaidCategoriesPanel(for: signal)
                    .frame(width: overlaidCategoriesPanelWidth)
                    .background(Color(nsColor: .windowBackgroundColor))
            }

            if let topomapSample {
                Divider()
                TopomapPanelView(
                    layout: recording.sensorLayout,
                    values: topomapValues(at: topomapSample, in: signal),
                    timeSeconds: signal.samplingRate > 0 ? Double(topomapSample) / signal.samplingRate : 0,
                    channelName: { eegChannelDisplayName(index: $0, signal: signal) },
                    onTapChannel: { openChannelInspector(channel: $0) },
                    onClose: { self.topomapSample = nil }
                )
                .frame(width: topomapPanelWidth)
                .background(Color(nsColor: .windowBackgroundColor))
            }

            if let relSample = epoching.butterflyTopomapRelativeSample, epoching.isAveraged {
                Divider()
                averagedTopomapPanel(for: signal, relativeSample: relSample)
                    .frame(width: topomapPanelWidth)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    // MARK: - Controls

    /// Return toolbar text only when the user’s toolbar-label preference is enabled.
    private func toolbarButtonLabel(_ label: String) -> String? {
        showsToolbarButtonLabels ? label : nil
    }

    /// Format amplitude with precision appropriate to its magnitude.
    private func formatAmplitudeScale(_ value: Double) -> String {
        if value < 100 {
            return String(Int(value.rounded()))
        }
        if value < 1_000 {
            return String(Int((value / 10).rounded() * 10))
        }
        return String(Int((value / 100).rounded() * 100))
    }

    /// Build processing menus and display controls, passing each operation its intended pipeline input.
    private func controls(for signal: MFFSignalData, base: MFFSignalData, wicaInput: MFFSignalData, waveletInput: MFFSignalData, continuousSignal: MFFSignalData) -> some View {
        HStack(spacing: 16) {
            toolbarScaleControls()

            HStack(spacing: 6) {
            Button {
                gradient.showsPopover.toggle()
            } label: {
                ToolbarIcon(
                    name: "icon.mri",
                    label: toolbarButtonLabel("MRI"),
                    isActive: gradient.correctedSignal != nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("MRI")
            .disabled(gradient.isProcessing)
            .help(gradient.correctedSignal != nil
                ? "Gradient artifact removed using \(gradient.trMarkerCode) triggers."
                : "MR artifact removal")
            .popover(isPresented: $gradient.showsPopover, arrowEdge: .bottom) {
                mriPopover(for: recording.signal)
            }

            Button {
                showsFilterPopover.toggle()
            } label: {
                ToolbarIcon(
                    name: "icon.filter",
                    label: toolbarButtonLabel("FILTER"),
                    isActive: filter.output != nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter")
            .disabled(filter.isFiltering)
            .help(filter.output != nil
                ? "Active: \(filter.activeFilterSummary)"
                : "Apply a cutoff / notch / average-reference filter")
            .popover(isPresented: $showsFilterPopover, arrowEdge: .bottom) {
                filterPopover(for: base)
            }

            Menu {
                Button("Define Artifact…") {
                    if let defaultChannel = defaultArtifactTemplateChannel(in: signal) {
                        openArtifactTemplateSheet(for: signal, clickedChannel: defaultChannel)
                    }
                }
                .disabled(activeSelectionRange(in: signal) == nil || defaultArtifactTemplateChannel(in: signal) == nil)

                Button("Review Artifacts…") {
                    openArtifactReviewSheet()
                }
                .disabled(template.isApplying || artifactVM.isCleaning || artifactVM.isDetecting
                    || !template.definedArtifacts.contains { ArtifactReviewEngine.canReview($0)
                    && !ArtifactReviewEngine.candidates(for: $0).isEmpty })

                Button("Clean Artifacts…") {
                    artifactVM.showsCleaningSheet = true
                }
                .disabled(template.definedArtifacts.isEmpty)

                Toggle("Show Applied Correction", isOn: Binding(
                    get: { artifactVM.cleaningIsEnabled },
                    set: { setArtifactCleaningEnabled($0) }
                ))
                .disabled(artifactVM.cleanedSignal == nil)
                .help(artifactVM.cleanedSignal == nil
                    ? "Apply artifact cleaning before toggling the corrected signal."
                    : "Switch between the artifact-corrected signal and the uncorrected signal.")

                Divider()

                Toggle("Eye Blink", isOn: $detectsEyeBlinkArtifacts)
                Toggle("Eye Movement", isOn: $detectsEyeMovementArtifacts)

                Button("Threshold Settings…") {
                    artifactVM.showsThresholdSheet = true
                }
                if !detectsEyeBlinkArtifacts, !detectsEyeMovementArtifacts {
                    Text("Enable Eye Blink or Eye Movement above to detect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                Button("ICA…") {
                    openICASheet(for: base)
                }
                .help("Run or review ICA components. Threshold artifact detection remains enabled independently.")

                Divider()

                Button(ecg.isEnabled ? "Configure ECG / QRS Detection…" : "ECG / QRS Detection…") {
                    openECGDetectionSheet(for: continuousSignal)
                }
                if ecg.isEnabled {
                    Button("Turn Off ECG Detection") {
                        ecg.isEnabled = false
                        artifactVM.detectionRefreshToken += 1
                    }
                }
                Button(bcg.detectsArtifacts ? "Configure BCG Detection…" : "BCG Detection…") {
                    bcg.showsSheet = true
                }
                if bcg.detectsArtifacts {
                    Button("Turn Off BCG Detection") {
                        disableBCGDetection()
                    }
                }

                Divider()

                Button("Saccadic Spike Potential…") {
                    openSaccadicSpikeSheet(for: continuousSignal)
                }

                Button("Corneo-Retinal Dipole…") {
                    openCorneoRetinalSheet(for: continuousSignal)
                }

                Button("Movement Artifact (PCA)…") {
                    openMovementPCASheet(for: continuousSignal)
                }
                .disabled(continuousSignal.isAveraged)

                Button("Muscle Artifact (BSS-CCA)…") {
                    openMuscleBSSCCASheet(for: continuousSignal)
                }
                .disabled(continuousSignal.isAveraged || continuousSignal.samplingRate / 2 < MuscleBSSCCAConfiguration.default.emgBandHighHz)
                .help(continuousSignal.isAveraged
                      ? "MAAC-4 operates on single-trial or continuous data, not averages."
                      : continuousSignal.samplingRate / 2 < MuscleBSSCCAConfiguration.default.emgBandHighHz
                        ? "The signal's Nyquist bandwidth does not cover the default 15–30 Hz EMG classifier band."
                        : "Analyze and review MAAC-4 muscle ranges before adding them to Clean Artifacts.")

                Divider()

                Button("Wavelet Artifact Explorer…") {
                    openWaveletArtifactExplorer(for: continuousSignal)
                }
                .disabled(waveletExplorer.isRunning)

                Divider()

                Button("W-ICA (Experimental)…") {
                    openWICASheet(for: wicaInput)
                }
                .disabled(wica.isAnalyzing || wica.isApplying || wicaInput.isAveraged)
                .help("Fit ICA, inspect ICLabel evidence, then wavelet-threshold all or selected component activations.")

                Toggle("Show W-ICA", isOn: Binding(
                    get: { wica.isEnabled },
                    set: { enabled in
                        wica.isEnabled = enabled
                        wavelet.clearResults()
                        invalidateInterpolations()
                        invalidateEpochsForSignalChange()
                    }
                ))
                    .disabled(wica.cleanedSignal == nil)

                Button("Revert W-ICA") {
                    wica.revert()
                    wavelet.clearResults()
                    invalidateInterpolations()
                    invalidateEpochsForSignalChange()
                }
                .disabled(wica.cleanedSignal == nil)

                Divider()

                Button("Wavelet Reduction…") {
                    openWaveletReductionSheet(input: waveletInput)
                }

                Toggle("Show Wavelet Reduction", isOn: Binding(
                    get: { wavelet.isEnabled },
                    set: { setWaveletReductionEnabled($0) }
                ))
                .disabled(wavelet.reducedSignal == nil)
                .help(wavelet.reducedSignal == nil
                    ? "Run wavelet reduction before toggling the reduced signal."
                    : "Switch between the wavelet-reduced signal and the input signal.")

                Button("Revert Wavelet Reduction") {
                    revertWaveletReduction()
                }
                .disabled(wavelet.reducedSignal == nil)
            } label: {
                ToolbarIcon(
                    name: "icon.artifacts",
                    label: toolbarButtonLabel("ARTIFACTS"),
                    isActive: artifactsAreActive
                )
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("Artifacts")
            .help(artifactHelpText)

            Menu {
                Button("Segment…") {
                    openPSASheet(for: continuousSignal)
                }

                Button("Average Current Epochs") {
                    averageCurrentEpochs()
                }
                .disabled(segmentedEpochSignal == nil || segmentedEpochSegments.isEmpty)

                if segmentedEpochSignal != nil, !segmentedEpochSegments.isEmpty {
                    Button(epoching.showsDecisionMatrix ? "Hide Decision Matrix" : "Show Decision Matrix") {
                        if epoching.showsDecisionMatrix {
                            epoching.showsDecisionMatrix = false
                        } else {
                            averageCurrentEpochs()
                        }
                    }
                    .disabled(epoching.isApplying)
                }

                Toggle("Average Reference", isOn: $epoching.averageReference)
                    .disabled(epoching.epochedSignal == nil)
                    .help("Re-reference the epochs to the common average of the good channels (excludes bad channels, uses interpolated values).")

                Toggle("Baseline Correction (pre-stimulus)", isOn: $epoching.baselineCorrected)
                    .disabled(epoching.epochedSignal == nil)
                    .help("Subtract each epoch's mean over the pre-stimulus interval from the whole epoch.")

                Button(epoching.showsButterflyPlot ? "Hide Butterfly" : "Show Butterfly") {
                    epoching.showsButterflyPlot.toggle()
                    if !epoching.showsButterflyPlot {
                        epoching.butterflyTopomapRelativeSample = nil
                    }
                }
                .disabled(!epoching.isAveraged || epoching.epochedSignal == nil)

                if epoching.epochedSignal != nil {
                    Divider()
                    Button("Undo Segmentation", role: .destructive) {
                        undoSegmentation()
                    }
                    .disabled(!canUndoSegmentation)
                    .help(canUndoSegmentation
                          ? "Return to the state the epochs were built from. Segmentation remains available for redo until different processing replaces it."
                          : "These epochs came with the file, so there is no earlier state in this session to return to.")
                }
            } label: {
                ToolbarIcon(
                    name: "icon.process",
                    label: toolbarButtonLabel("PROCESS"),
                    isActive: epoching.epochedSignal != nil
                )
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("Processing")
            .help("Segment the recording into event-locked epochs")

            Menu {
                Button {
                    eegAnalysis.syncArtifactSources(eegArtifactRejectionSources())
                    eegAnalysis.showsSheet = true
                } label: {
                    Label("EEG Analysis…", systemImage: "waveform.path.ecg")
                }

                Button {
                    rhythmicityExplorer.showsSheet = true
                } label: {
                    Label("Rhythmicity Explorer…", systemImage: "waveform.path")
                }
            } label: {
                ToolbarIcon(
                    name: "icon.eeg-processing",
                    label: toolbarButtonLabel("EEG"),
                    isActive: eegAnalysis.result != nil || rhythmicityExplorer.showsSheet
                )
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("EEG analyses")
            .help(eegAnalysis.result == nil ? "Choose an EEG analysis" : "Choose an EEG analysis; EEG analysis results are ready")

            Button {
                showsEventsPanel.toggle()
            } label: {
                ToolbarIcon(
                    name: "icon.events",
                    label: toolbarButtonLabel("EVENTS"),
                    isActive: showsEventsPanel
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Events")
            .help(showsEventsPanel ? "Hide the events panel" : "Show the events panel")

            if let topomapSample {
                Button("Mark Time Point") {
                    addMarker(atSample: topomapSample, in: signal)
                }
                .help("Save a marker at the current topomap cursor.")
            }
            }

            Spacer(minLength: 12)

            toolbarStatusAndModeControls(for: signal)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    /// Build amplitude and optional time sliders plus the shared physical-units popover.
    func toolbarScaleControls(showsTimeScale: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Scale")
                    .font(.caption.weight(.semibold))
                    .frame(width: 72, alignment: .leading)
                Slider(value: amplitudeScaleSliderBinding, in: amplitudeScaleSliderBounds)
                    .frame(width: 170)
                    .help("Lower values make traces taller.")
                scaleReadout(WaveformScaleUnits.sensitivityLabel(
                    amplitudeScale: amplitudeScale, rowHeight: channelRowHeight
                ))
            }

            if showsTimeScale {
                HStack(spacing: 8) {
                    Text("Time Scale")
                        .font(.caption.weight(.semibold))
                        .frame(width: 72, alignment: .leading)
                    Slider(value: Binding(get: { timeScale }, set: { timeScale = $0 }), in: 0.2...8, step: 0.1)
                        .frame(width: 170)
                    scaleReadout(WaveformScaleUnits.sweepLabel(
                        timeScale: timeScale, samplingRate: scaleUnitsSamplingRate
                    ))
                }
            }
        }
        // Once for the whole control. Both readouts open the same sheet, and two
        // `.popover` modifiers sharing one binding would each try to present it.
        .popover(isPresented: $showsScaleUnitsPopover, arrowEdge: .bottom) {
            scaleUnitsPopover()
        }
    }

    /// The readout beside a scale slider.
    ///
    /// One line, in physical units only, **left**-justified in a fixed frame —
    /// which is what makes the amplitude and time rows line up with each other.
    /// The first version stacked the raw value above the physical one and
    /// right-aligned each in a differently-sized frame (86 pt and 64 pt), so the
    /// two rows could not agree on an edge in either direction. The raw
    /// `amplitudeScale` and `timeScale` numbers moved into the popover, where
    /// they are still available but are not the headline.
    @ViewBuilder
    private func scaleReadout(_ label: String) -> some View {
        Button {
            showsScaleUnitsPopover = true
        } label: {
            Text(label)
                .font(.caption.monospacedDigit())
                .frame(width: scaleReadoutWidth, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to type an exact sensitivity or sweep speed.")
    }

    /// Wide enough for the longest reading either row produces — "9.6 µV/mm" —
    /// so neither truncates and both share one left edge.
    private var scaleReadoutWidth: CGFloat { 80 }

    /// Convert the current half-row amplitude to nominal microvolts per millimeter.
    private var currentSensitivity: Double {
        WaveformScaleUnits.microvoltsPerMillimeter(
            amplitudeScale: amplitudeScale,
            rowHeight: channelRowHeight
        )
    }

    /// Use the processed continuous signal for channel-set compatibility, falling back to loaded data.
    private var displayChannelSignal: MFFSignalData? {
        continuousProcessedSignal ?? recording.signal
    }

    /// Number of channels available to the display-channel selector.
    private var displayChannelTotalCount: Int {
        displayChannelSignal?.numberOfChannels ?? 0
    }

    /// Sensor-net identifier used to find compatible saved channel sets.
    private var displayChannelNetType: String? {
        recording.sensorLayout?.name
    }

    /// Find saved channel sets compatible with this recording’s channel count and net type.
    private var compatibleDisplayChannelSets: [ChannelSet] {
        DisplayChannelsResolver.compatibleSets(
            from: ChannelSetStore.shared.allSets,
            channelCount: displayChannelTotalCount,
            netType: displayChannelNetType
        )
    }

    /// Resolve the selected saved set only if it is still compatible with the recording.
    private var activeDisplayChannelSet: ChannelSet? {
        DisplayChannelsResolver.resolvedSet(
            id: displayedChannelSetID,
            sets: ChannelSetStore.shared.allSets,
            channelCount: displayChannelTotalCount,
            netType: displayChannelNetType
        )
    }

    /// Count unique valid selected channels, otherwise use the full count with a minimum of one.
    var displayedChannelCount: Int {
        activeDisplayChannelSet?.channelIndices.reduce(into: Set<Int>()) { result, index in
            if (0..<displayChannelTotalCount).contains(index) { result.insert(index) }
        }.count ?? max(displayChannelTotalCount, 1)
    }

    /// Route channel-set selection writes through the sensitivity-preserving setter.
    private var displayChannelSetBinding: Binding<ChannelSet.ID?> {
        Binding(
            get: { activeDisplayChannelSet?.id },
            set: { setDisplayedChannelSetID($0) }
        )
    }

    /// Human-readable name of the active display subset, or the all-channel default.
    private var displayChannelSetSummary: String {
        "\(min(displayedChannelCount, displayChannelTotalCount)) of \(displayChannelTotalCount)"
    }

    /// Validate a display-set selection and preserve physical sensitivity while row geometry changes.
    private func setDisplayedChannelSetID(_ id: ChannelSet.ID?) {
        let resolvedID = DisplayChannelsResolver.resolvedSet(
            id: id,
            sets: ChannelSetStore.shared.allSets,
            channelCount: displayChannelTotalCount,
            netType: displayChannelNetType
        )?.id
        guard resolvedID != displayedChannelSetID else { return }

        let sensitivity = currentSensitivity
        displayedChannelSetID = resolvedID
        setSensitivity(sensitivity)
        syncScaleUnitEntries()
    }

    /// Present the shared channel-set utility and open its editor window.
    private func manageChannelSets() {
        ChannelsWindowModel.shared.present(tab: .channelSets)
        openWindow(id: EVAApp.channelSetsWindowID)
    }

    /// Maximum selectable fixed density, constrained by available channels and the layout limit.
    private var densityMaximumCount: Int {
        min(max(displayChannelTotalCount, 1), WaveformDensityLayout.maximumChannelsPerScreen)
    }

    /// Describe fit mode or the requested fixed count relative to available channels.
    private var densitySummary: String {
        switch waveformDensityMode {
        case .fit:
            return "Fit · \(min(waveformDensityGeometry.channelsPerScreen, displayedChannelCount)) now"
        case .fixed(let count):
            let target = min(max(count, 1), densityMaximumCount)
            let current = min(target, displayedChannelCount)
            return current < target ? "\(current) now · target \(target)" : "\(current)"
        }
    }

    /// Route density-picker writes through the sensitivity-preserving setter.
    private var densityModeBinding: Binding<WaveformDensityMode> {
        Binding(
            get: { waveformDensityMode },
            set: { setDensityMode($0) }
        )
    }

    /// Map a numeric density slider onto a clamped fixed channel count.
    private var densityCountBinding: Binding<Double> {
        Binding(
            get: {
                switch waveformDensityMode {
                case .fit:
                    return Double(min(waveformDensityGeometry.channelsPerScreen, densityMaximumCount))
                case .fixed(let count):
                    return Double(min(count, densityMaximumCount))
                }
            },
            set: { value in
                setDensityMode(.fixed(Int(value.rounded())))
            }
        )
    }

    /// Change density while preserving physical sensitivity and refreshing the editable unit fields.
    private func setDensityMode(_ mode: WaveformDensityMode) {
        let bounded: WaveformDensityMode
        switch mode {
        case .fit:
            bounded = .fit
        case .fixed(let count):
            bounded = .fixed(min(max(count, 1), densityMaximumCount))
        }
        guard bounded != waveformDensityMode else { return }

        let sensitivity = currentSensitivity
        waveformDensityMode = bounded
        setSensitivity(sensitivity)
        syncScaleUnitEntries()
    }

    /// Accept meaningful viewport-height changes and preserve sensitivity as rows resize.
    private func updateVerticalWaveformViewportHeight(_ height: CGFloat) {
        let bounded = max(height, 1)
        guard abs(bounded - verticalWaveformViewportHeight) >= geometryUpdateQuantum else { return }

        let sensitivity = currentSensitivity
        verticalWaveformViewportHeight = bounded
        // Fixed density derives row height from the viewport, so every accepted
        // resize must re-derive amplitudeScale from the pre-resize sensitivity.
        // Comparing only the latest row-height delta lets many small window
        // changes accumulate into a visible sensitivity drift.
        setSensitivity(sensitivity)
        syncScaleUnitEntries()
    }

    /// Clamp physical sensitivity, convert it into half-row amplitude and refresh the displayed value.
    private func setSensitivity(_ value: Double) {
        let bounded = min(
            max(value, sensitivitySliderBounds.lowerBound),
            sensitivitySliderBounds.upperBound
        )
        amplitudeScale = clampedAmplitudeScale(
            WaveformScaleUnits.amplitudeScale(
                forMicrovoltsPerMillimeter: bounded,
                rowHeight: channelRowHeight
            )
        )
    }

    /// Format row pitch with one decimal for small rows and whole points for larger rows.
    private func formatRowPitch(_ value: CGFloat) -> String {
        value >= 20 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    /// Typed entry in physical units, plus the clinical preset.
    ///
    /// The units are **nominal** — 72 points to the inch — because the true size
    /// of a point needs the display's physical dimensions, which macOS reports
    /// from EDID and which is wrong or missing on plenty of external monitors.
    /// Saying so in the popover is the point: a figure stated with authority and
    /// quietly false would be worse than no figure at all. See
    /// `WaveformScaleUnits`.
    @ViewBuilder
    private func scaleUnitsPopover() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Display Scale")
                .font(.headline)

            Text("±\(formatAmplitudeScale(amplitudeScale)) µV per half row  ·  "
                 + String(format: "%.1f×", timeScale) + " time")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Sensitivity").font(.caption)
                    TextField("", text: $sensitivityEntry)
                        .frame(width: 64)
                        .onSubmit(applySensitivityEntry)
                    Text("µV/mm").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Sweep").font(.caption)
                    TextField("", text: $sweepEntry)
                        .frame(width: 64)
                        .onSubmit(applySweepEntry)
                    Text("mm/s").font(.caption).foregroundStyle(.secondary)
                }
            }
            .textFieldStyle(.roundedBorder)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Display Channels")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(displayChannelSetSummary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Picker("Display Channels", selection: displayChannelSetBinding) {
                    Text("All Channels").tag(ChannelSet.ID?.none)
                    if !compatibleDisplayChannelSets.isEmpty {
                        Divider()
                        ForEach(compatibleDisplayChannelSets) { set in
                            Text("\(set.name) (\(Set(set.channelIndices).count))")
                                .tag(ChannelSet.ID?.some(set.id))
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Manage Channel Sets…", action: manageChannelSets)
                    .buttonStyle(.link)
                    .font(.caption)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Channels on screen")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(densitySummary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Picker("Channels on screen", selection: densityModeBinding) {
                    Text("Fit").tag(WaveformDensityMode.fit)
                    Text("16")
                        .tag(WaveformDensityMode.fixed(16))
                        .disabled(densityMaximumCount < 16)
                    Text("32")
                        .tag(WaveformDensityMode.fixed(32))
                        .disabled(densityMaximumCount < 32)
                    Text("64")
                        .tag(WaveformDensityMode.fixed(64))
                        .disabled(densityMaximumCount < 64)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Text("1")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(
                        value: densityCountBinding,
                        in: 1 ... Double(densityMaximumCount),
                        step: 1
                    )
                    Text("\(densityMaximumCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text("Row pitch \(formatRowPitch(waveformDensityGeometry.rowPitch)) pt · sensitivity preserved")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                Text("Fit follows the window; a fixed count stays fixed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button("Apply") {
                    applySensitivityEntry()
                    applySweepEntry()
                }
                .keyboardShortcut(.defaultAction)
                Button("Clinical") {
                    setSensitivity(WaveformScaleUnits.clinicalMicrovoltsPerMillimeter)
                    timeScale = clampedTimeScale(
                        WaveformScaleUnits.timeScale(
                            forMillimetersPerSecond: WaveformScaleUnits.clinicalMillimetersPerSecond,
                            samplingRate: scaleUnitsSamplingRate
                        )
                    )
                    syncScaleUnitEntries()
                }
                .help("Sets sensitivity to 7 µV/mm and sweep speed to 30 mm/s. Channel density is unchanged.")
            }

            Divider()

            Text("Nominal millimetres, assuming 72 points per inch. EVA does not "
                 + "yet measure this display, so on-screen size may differ. Exported "
                 + "PDFs are exact at 100%.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
        }
        .padding(14)
        .onAppear(perform: syncScaleUnitEntries)
    }

    /// The loaded file's rate, because the sweep speed genuinely depends on it —
    /// see `WaveformScaleUnits.pointsPerSecond`. Falls back to the rate the
    /// stride was designed around so an empty window still shows a sane number.
    private var scaleUnitsSamplingRate: Double {
        let rate = recording.signal?.samplingRate ?? 0
        return rate > 0 ? rate : referenceDisplaySampleRate
    }

    /// Refresh editable sensitivity/sweep text from the current numeric display settings.
    private func syncScaleUnitEntries() {
        sensitivityEntry = WaveformScaleUnits.format(
            WaveformScaleUnits.microvoltsPerMillimeter(
                amplitudeScale: amplitudeScale, rowHeight: channelRowHeight
            )
        )
        sweepEntry = WaveformScaleUnits.format(
            WaveformScaleUnits.millimetersPerSecond(
                timeScale: timeScale, samplingRate: scaleUnitsSamplingRate
            )
        )
    }

    /// Apply positive numeric sensitivity text; restore the current value when input is invalid.
    private func applySensitivityEntry() {
        guard let value = Double(sensitivityEntry), value > 0 else {
            syncScaleUnitEntries()
            return
        }
        setSensitivity(value)
        syncScaleUnitEntries()
    }

    /// Convert positive sweep-speed text into a clamped horizontal time scale.
    private func applySweepEntry() {
        guard let value = Double(sweepEntry), value > 0 else {
            syncScaleUnitEntries()
            return
        }
        timeScale = clampedTimeScale(
            WaveformScaleUnits.timeScale(
                forMillimetersPerSecond: value, samplingRate: scaleUnitsSamplingRate
            )
        )
        syncScaleUnitEntries()
    }

    /// Both clamps exist so a typed value out of the slider's range lands at the
    /// edge rather than silently doing nothing — and so the readout that follows
    /// reports what was actually applied rather than what was asked for.
    private func clampedAmplitudeScale(_ value: Double) -> Double {
        min(max(value, amplitudeScaleBounds.lowerBound), amplitudeScaleBounds.upperBound)
    }

    /// Restrict horizontal zoom to the supported 0.2–8 range.
    private func clampedTimeScale(_ value: Double) -> Double {
        min(max(value, 0.2), 8)
    }

    /// Build a compact two-column selector for averaged-data workspaces.
    func averagedModePicker() -> some View {
        // A 2×2 grid of buttons rather than one long segmented control: the
        // "Time-Frequency" label no longer truncates, and the control is far
        // narrower so it doesn't crowd the process/history area.
        let modes = EpochingViewModel.AveragedDisplayMode.allCases
        return VStack(spacing: 4) {
            ForEach(Array(stride(from: 0, to: modes.count, by: 2)), id: \.self) { start in
                HStack(spacing: 4) {
                    ForEach(start..<min(start + 2, modes.count), id: \.self) { index in
                        averagedModeButton(modes[index])
                    }
                }
            }
        }
        .frame(width: 240)
        .help("Switch between waveform rows, averages, single-trial analysis, and the time-frequency view.")
    }

    @ViewBuilder
    /// Draw one workspace-mode button and distinguish the active mode.
    private func averagedModeButton(_ mode: EpochingViewModel.AveragedDisplayMode) -> some View {
        let selected = epoching.averagedDisplayMode == mode
        let label = Label(mode.rawValue, systemImage: mode.systemImage)
            .font(.caption)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
        if selected {
            Button { epoching.averagedDisplayMode = mode } label: { label }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            Button { epoching.averagedDisplayMode = mode } label: { label }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    /// Combine recording identification, status reporting and optional averaged-data mode selection.
    func toolbarStatusAndModeControls(for signal: MFFSignalData) -> some View {
        HStack(alignment: .center, spacing: 10) {
            EVAWordmark()
                .padding(.trailing, 14)

            VStack(alignment: .leading, spacing: 4) {
                statusLog()

                Text(recordingToolbarSummary(for: signal))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 300, idealWidth: 440, maxWidth: 480, alignment: .leading)
            .layoutPriority(1)

            if epoching.isAveraged {
                averagedModePicker()
                    .frame(width: 315)
            }
        }
    }

    /// Format the recording’s sensor net, channel count, rate, duration and display polarity.
    private func recordingToolbarSummary(for signal: MFFSignalData) -> String {
        var parts = [String]()
        if let netName = recording.sensorLayout?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !netName.isEmpty {
            parts.append(netName)
        }
        parts.append("\(signal.numberOfChannels) ch")
        parts.append("\(Int(signal.samplingRate)) Hz")
        parts.append("\(String(format: "%.1f", signal.duration)) s")
        parts.append("positive up")
        return parts.joined(separator: " · ")
    }

    // MARK: - Status log

    // `StatusHistoryEntry` moved to `WaveformUIModels.swift` (B4), beside
    // `RecordingStatusModel`, which now owns the history.

    /// Messages currently worth surfacing, gathered from each feature's status.
    private var activeLogMessages: [StatusLogLine] {
        var lines: [StatusLogLine] = []
        if !gradient.isProcessing, let mriStatus = gradient.statusMessage {
            lines.append(StatusLogLine(source: "MRI", text: mriStatus, isError: gradient.statusIsError))
        }
        if !filter.isFiltering, let filterStatusMessage = filter.statusMessage {
            lines.append(StatusLogLine(source: "Filter", text: filterStatusMessage, isError: filter.statusIsError))
        }
        if let psaStatus = epoching.statusMessage {
            lines.append(StatusLogLine(source: "Segment", text: psaStatus, isError: false))
        }
        if let channelStatusMessage {
            lines.append(StatusLogLine(source: "Channel", text: channelStatusMessage, isError: channelStatusIsError))
        }
        // A repair the record claims that this session could not re-solve. It
        // gets its own source line so it lands in the status history and stays
        // there, rather than living only in the transient channel status that
        // the next click overwrites (ROADMAP RW-1 item 3).
        if !channels.interpolationLost.isEmpty {
            let list = channels.interpolationLost.keys.sorted()
                .map { "Ch \($0 + 1)" }
                .joined(separator: ", ")
            lines.append(StatusLogLine(
                source: "Interpolation",
                text: "Interpolation lost for \(list) — those channels are marked bad instead.",
                isError: true
            ))
        }
        if let chanStatus = chanHealth.statusMessage {
            lines.append(StatusLogLine(source: "Channel Health", text: chanStatus, isError: false))
        }
        if let segStatus = segHealth.statusMessage {
            lines.append(StatusLogLine(source: "Segment Health", text: segStatus, isError: false))
        }
        if let cleaningStatus = artifactVM.cleaningStatusMessage {
            lines.append(StatusLogLine(source: "Artifact", text: cleaningStatus, isError: false))
        }
        if let explorerStatus = waveletExplorer.statusMessage {
            lines.append(StatusLogLine(source: "Wavelet", text: explorerStatus, isError: false))
        }
        if let waveletStatus = wavelet.statusMessage {
            lines.append(StatusLogLine(source: "Wavelet Reduction", text: waveletStatus, isError: false))
        }
        if let mffExportStatusMessage {
            lines.append(StatusLogLine(source: "Export", text: mffExportStatusMessage, isError: false))
        }
        return lines
    }

    /// Appends any newly-changed status messages to the scrollable history.
    private func recordStatusHistory(_ lines: [StatusLogLine]) {
        for line in lines where lastRecordedStatusBySource[line.source] != line.text {
            lastRecordedStatusBySource[line.source] = line.text
            statusHistory.append(StatusHistoryEntry(
                source: line.source,
                text: line.text,
                isError: line.isError,
                date: Date()
            ))
        }
        if statusHistory.count > 200 {
            statusHistory.removeFirst(statusHistory.count - 200)
        }
    }

    /// One source instead of reaching into each view model by name, so a new
    /// long-running stage appears here by reporting progress rather than by
    /// editing this property. See `OperationProgressCenter`.
    private var activeOperationProgress: [OperationProgress] {
        recordingStore.operationProgress.operations
    }

    /// Flattens the eight view models the status area reads into one comparable
    /// value, so `StatusLogView` re-renders only when the displayed status
    /// changes. See `StatusLogView.swift` for why this boundary exists.
    private var statusLogSnapshot: StatusLogSnapshot {
        var snapshot = StatusLogSnapshot()

        // Rich progress comes from the one center; the fallback bars below are
        // for stages that only report a bare fraction.
        snapshot.operations = recordingStore.operationProgress.operations
        if gradient.isProcessing, gradient.operationProgress == nil {
            snapshot.progressRows.append(StatusLogProgressRow(label: "MRI", value: gradient.progress))
        }
        if filter.isFiltering, filter.operationProgress == nil {
            snapshot.progressRows.append(StatusLogProgressRow(label: "Filter", value: filter.progress))
        }
        if let cleaningProgress = artifactVM.cleaningProgress {
            snapshot.progressRows.append(StatusLogProgressRow(label: "Artifact", value: cleaningProgress.fraction))
        }
        if waveletExplorer.isRunning {
            snapshot.progressRows.append(StatusLogProgressRow(label: "Wavelet", value: waveletExplorer.progress))
        }
        if wavelet.isRunning {
            snapshot.progressRows.append(StatusLogProgressRow(label: "Reduction", value: wavelet.progress))
        }
        if channels.isAnalyzingHealth, chanHealth.operationProgress == nil {
            snapshot.progressRows.append(StatusLogProgressRow(label: "Health", value: channels.healthProgress))
        }
        if segHealth.isAnalyzing {
            snapshot.progressRows.append(StatusLogProgressRow(label: "Segments", value: segHealth.progress))
        }
        if isExportingMFF {
            snapshot.progressRows.append(StatusLogProgressRow(label: "MFF", value: 0.5))
        }

        snapshot.messages = activeLogMessages
        return snapshot
    }

    /// Consolidated status/progress area shown at the far right of the toolbar,
    /// so individual buttons no longer push inline messages into the layout.
    func statusLog() -> some View {
        StatusLogView(
            snapshot: statusLogSnapshot,
            onActivate: {
                // Open on whichever tab answers the question you probably have:
                // if something is running, that; otherwise the tree. Preserves
                // what the old two-popover switch did, without making the other
                // half unreachable — which is what it used to do.
                recordingStore.status.statusPopoverTab =
                    activeOperationProgress.isEmpty ? .history : .queue
                showsStatusHistory = true
            }
        )
        .equatable()
        .onChange(of: activeLogMessages) { _, lines in
            recordStatusHistory(lines)
        }
        .popover(isPresented: binding(recordingStore.status, \.showsStatusHistory), arrowEdge: .bottom) {
            ProcessingStatusPopoverView(
                operations: activeOperationProgress,
                statusHistory: statusHistory,
                historyNodes: historyRailNodes,
                historyShortID: recordingStore.processingHistory.currentShortID,
                canStepBack: recordingStore.processingHistory.canStepBack,
                canStepForward: recordingStore.processingHistory.canStepForward,
                tab: binding(recordingStore.status, \.statusPopoverTab),
                onClearStatusHistory: { statusHistory.removeAll() },
                onSelectNode: { requestNavigation(to: EVAHistoryNodeID(hex: $0)) },
                onStepBack: { stepHistoryBack() },
                onStepForward: { stepHistoryForward() },
                onFork: { forkToNewWindow() },
                onForkNode: { forkNode(EVAHistoryNodeID(hex: $0)) },
                onCompare: { showsWindowComparison = true },
                comparableWindowCount: WindowComparisonRegistry.shared
                    .comparisonCandidates(for: recording.id).count,
                cacheSummary: recordingStore.processingHistory.snapshotBudgetSummary,
                onTogglePinNode: { togglePin(EVAHistoryNodeID(hex: $0)) },
                onRenameNode: { beginRenamingHistoryNode(EVAHistoryNodeID(hex: $0)) },
                onDismissNode: { recordingStore.processingHistory.dismissNoOutput(EVAHistoryNodeID(hex: $0)) }
            )
        }
    }



    // MARK: - Waveform area

    @ViewBuilder
    /// Build aligned labels, marker lanes and scrolling traces, with pinned physiological channels.
    /// All overlays use the same plot coordinates so selections and cursors track the signal.
    private func waveformArea(for signal: MFFSignalData, events: [MFFEvent], isShowingEpochs: Bool) -> some View {
        let plotWidth = plotWidth(for: signal)
        let displayStride = displaySampleStride(for: signal)
        let displayedChannelIndices = channelIndices(in: signal)
        let channelStackHeight = WaveformDensityLayout.stackHeight(
            rowCount: displayedChannelIndices.count,
            geometry: waveformDensityGeometry
        )

        // Stagger events from different source XML files into vertical lanes so
        // overlapping markers/labels stay legible. Cap the lane count so the
        // track doesn't grow without bound.
        let eventSignature = EventTrackEventSignature(events: events)
        let sourceSummary = eventTrackSourceSummary.signature == eventSignature
            ? eventTrackSourceSummary
            : EventTrackSourceSummary(events: events, signature: eventSignature)
        let eventLaneCount = max(min(sourceSummary.sourceCount, EventTrackView.maxLanes), 1)
        let dynamicEventTrackHeight = eventTrackHeight + CGFloat(eventLaneCount - 1) * EventTrackView.laneSpacing

        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Events")
                        .font(.system(.headline, design: .monospaced))
                    if let recordingStartTime = signal.recordingStartTime {
                        Text(recordingStartTime.formatted(date: .abbreviated, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(events.count) markers")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: labelColumnWidth, height: dynamicEventTrackHeight, alignment: .topLeading)

                EventTrackView(
                    events: events,
                    samplingRate: signal.samplingRate,
                    timeScale: timeScale,
                    sampleStride: displayStride,
                    contentOffset: horizontalOffset,
                    visibleRange: visibleHorizontalRange,
                    viewportWidth: horizontalViewportWidth,
                    isOptionKeyPressed: isOptionKeyPressed,
                    timeMarkerStyle: waveformTimeMarkerStyle,
                    laneCount: eventLaneCount,
                    onSelectEvent: { event, color in
                        selectEventFromTrack(event, color: color, in: signal)
                    }
                )
                .frame(maxWidth: .infinity, minHeight: dynamicEventTrackHeight, maxHeight: dynamicEventTrackHeight)
                .background(
                    WaveformRightClickMonitor { point in
                        eventTrackContextSample = sampleIndex(forContentX: point.x + horizontalOffset, in: signal)
                    }
                )
                .contentShape(Rectangle())
                .contextMenu {
                    splitFileContextMenu(for: signal)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 12) {
                    // Match the eager trace stack. A lazy label stack retains
                    // estimated positions for offscreen rows when density
                    // changes at the bottom; an explicit outer height does
                    // not invalidate those positions, so labels drift away
                    // from their traces (including the final VREF row).
                    VStack(alignment: .leading, spacing: rowSpacing) {
                        ForEach(displayedChannelIndices, id: \.self) { index in
                            channelLabel(index: index, signal: signal)
                                .id(index)
                        }
                    }
                    .frame(
                        width: labelColumnWidth,
                        height: channelStackHeight,
                        alignment: .topLeading
                    )

                    ScrollView(.horizontal, showsIndicators: true) {
                        // Plain `VStack`, not `LazyVStack` — deliberate, and measured.
                        //
                        // This stack's scroll container is the *horizontal* ScrollView,
                        // so a lazy stack here re-runs its placement algorithm on every
                        // horizontal offset change while its laziness (vertical) is
                        // governed by the outer vertical ScrollView. In `trace3.trace`
                        // that was ~30% of the wheel-scroll window —
                        // `LazyStack.place` 10.6%, `resolveIndexAndPosition` 10.5%,
                        // `StackPlacement.measureBackwards`/`flushBackwards` 9.1% —
                        // and **absent entirely** from the click-drag window, which is
                        // what pinned it to scrolling rather than to rendering.
                        //
                        // The rows are `.equatable()`, so eagerly building them is cheap
                        // (`WaveformChannelRow` is 0.55% of the whole trace).
                        // PERF-GUARD: horizontal-channel-stack-begin
                        VStack(alignment: .leading, spacing: rowSpacing) {
                            ForEach(displayedChannelIndices, id: \.self) { index in
                                waveformRow(index: index, channel: signal.data[index], plotWidth: plotWidth, signal: signal)
                            }
                        }
                        .frame(height: channelStackHeight, alignment: .top)
                        // PERF-GUARD: horizontal-channel-stack-end
                        // With overflow on, row chrome is drawn here — one layer
                        // beneath every trace — instead of by each row. That is
                        // the whole point: a row's own opaque background sits
                        // above the row before it, so self-drawn chrome covers
                        // exactly the downward bleed we are trying to reveal.
                        .background(alignment: .topLeading) {
                            channelRowBackdrop(for: signal, plotWidth: plotWidth)
                        }
                        // Each overlay is its own independent layer so that the
                        // selection band growing during a drag cannot relayout or
                        // shift the topomap cursor's rendering.
                        .overlay(alignment: .topLeading) { segmentHealthOverlay(for: signal) }
                        .overlay(alignment: .topLeading) { epochBoundaryOverlay(for: signal) }
                        .overlay(alignment: .topLeading) { selectionOverlay(for: signal) }
                        .overlay(alignment: .topLeading) { decisionMatrixFocusOverlay(for: signal) }
                        .overlay(alignment: .topLeading) { artifactHighlightOverlay(for: signal) }
                        .overlay(alignment: .topLeading) { cursorOverlay(for: signal) }
                        .overlay(alignment: .topLeading) { waveformHoverOverlay() }
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                updateWaveformHover(at: location, in: signal)
                                let channel = waveformHoverChannelIndex(atY: location.y, in: signal)
                                if recordingStore.selection.matrixHoverChannel != channel {
                                    recordingStore.selection.matrixHoverChannel = channel
                                }
                            case .ended:
                                waveformHoverInfo = nil
                                recordingStore.selection.matrixHoverChannel = nil
                            }
                        }
                        .background(
                            GeometryReader { proxy in
                                Color.clear
                                    .onChange(of: proxy.frame(in: .global).minX, initial: true) { _, newValue in
                                        updateWaveformContentMinX(newValue)
                                    }
                            }
                        )
                        .gesture(waveformInteractionGesture(in: signal))
                        .padding(.trailing, 20)
                    }
                    .frame(height: channelStackHeight, alignment: .top)
                    .scrollPosition(Binding(get: { horizontalScrollPosition }, set: { horizontalScrollPosition = $0 }))
                    // This horizontal scroller lives inside the vertical channel
                    // scroller, but its document height changes with density too.
                    // Keep its unused cross-axis pinned to the top; otherwise a
                    // bottom-of-record density change can preserve a stale
                    // vertical clip origin and hide the entire trace stack while
                    // the sibling label stack remains visible.
                    .defaultScrollAnchor(.top, for: .sizeChanges)
                    .scrollIndicators(.visible, axes: .horizontal)
                    .onScrollGeometryChange(
                        for: HorizontalViewport.self,
                        of: { geometry in
                            HorizontalViewport(
                                offsetX: quantizedGeometryValue(geometry.contentOffset.x),
                                width: quantizedGeometryValue(geometry.containerSize.width)
                            )
                        },
                        action: { _, newValue in
                            updateHorizontalViewport(newValue, plotWidth: plotWidth)
                        }
                    )
                }
                .padding(.horizontal, 20)
                .padding(.bottom, waveformDensityMode == .fit ? 16 : 0)
            }
            .scrollPosition(id: binding(recordingStore.selection, \.scrollToChannelRequest), anchor: .center)
            // Fixed density derives every row's pitch from this viewport. A
            // transient accessory (most notably the Option-key Jump strip)
            // therefore changes both the container height and, one layout pass
            // later, the full channel stack's height. Keep the bottom edge as
            // the size-change anchor so a view already scrolled to channels
            // 129/257 follows that contraction instead of retaining an offset
            // beyond the new end and exposing a large blank region.
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: proxy.size.height, initial: true) { _, newHeight in
                            updateVerticalWaveformViewportHeight(newHeight)
                        }
                }
            }

            // Pinned physio (PNS) pane: always visible below the EEG channels
            // (separated by a gap), sharing the EEG time axis. Like the events
            // bar, it stays put while the EEG channels scroll vertically.
            if showsPhysioChannels,
               let pns = displayedPhysioSignal(), !pns.data.isEmpty {
                physioPane(pns, eegSignal: signal)
            }

            if isOptionKeyPressed || selectedSampleRange != nil || isShowingEpochs {
                Divider()

                HStack(spacing: 16) {
                    if isOptionKeyPressed {
                        Text("Jump")
                            .font(.caption.weight(.semibold))
                            .frame(width: labelColumnWidth, alignment: .leading)

                        let maxOffset = horizontalMaximumOffset(for: plotWidth)
                        Slider(value: horizontalJumpBinding(plotWidth: plotWidth), in: 0...1)
                            .disabled(maxOffset <= geometryUpdateQuantum)
                            .help(maxOffset <= geometryUpdateQuantum
                                  ? "The entire waveform is already visible."
                                  : "Jump horizontally through the waveform.")
                    }

                    if let selectedSampleRange {
                        Text(selectionDescription(selectedSampleRange, in: signal))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Button("Clear Selection") {
                            clearSelection()
                        }
                        .font(.caption)
                    }

                    Spacer(minLength: 0)

                    if isShowingEpochs {
                        epochLegend()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            refreshEventTrackSourceSummary(events: events, signature: eventSignature)
        }
        .onChange(of: eventSignature) { _, newSignature in
            refreshEventTrackSourceSummary(events: events, signature: newSignature)
        }
    }

    /// Recompute event-source lane metadata only when its signature changes.
    private func refreshEventTrackSourceSummary(events: [MFFEvent], signature: EventTrackEventSignature) {
        guard eventTrackSourceSummary.signature != signature else { return }
        eventTrackSourceSummary = EventTrackSourceSummary(events: events, signature: signature)
    }

    @ViewBuilder
    /// Select averages, single-trial, time-frequency or waveform content for the active workspace mode.
    private func workspaceContent(
        displayMode: EpochingViewModel.AveragedDisplayMode,
        signal: MFFSignalData,
        events: [MFFEvent],
        eventsKey: WaveformDisplayedEventsCache.Key,
        isShowingEpochs: Bool
    ) -> some View {
        if displayMode == .averages {
            averagesWorkspace(for: signal)
                .transition(.opacity)
        } else if displayMode == .trials {
            singleTrialAnalysisWorkspace()
                .transition(.opacity)
        } else if displayMode == .timeFrequency {
            TimeFrequencyView(
                signal: epoching.segmentedEpochSignal ?? signal,
                recordingSourceRevision: signal.dataRevision.uuidString,
                segments: epoching.segmentedEpochSegments.categoryContributions,
                layout: recording.sensorLayout,
                epoching: epoching,
                rhythmicity: rhythmicityExplorer
            )
            .transition(.opacity)
        } else {
            waveformWorkspace(
                for: signal,
                events: events,
                eventsKey: eventsKey,
                isShowingEpochs: isShowingEpochs
            )
            .transition(.opacity)
        }
    }

    // The topomap and events panels moved to `TopomapPanelView.swift` and
    // `EventsPanelView.swift` (B2).

    // MARK: - Channel interpolation

    /// Returns `signal` with any interpolated channels swapped in.
    func applyInterpolations(to signal: MFFSignalData) -> MFFSignalData {
        let snapshot = channels.interpolationSnapshot
        guard !snapshot.isEmpty else { return signal }
        return recordingStore.interpolatedSignalResolver.resolveSynchronously(
            signal: signal,
            snapshot: snapshot
        )
    }

    /// Replaces channel `index` with a spherical-spline interpolation from the
    /// good channels of the currently displayed signal.
    /// `recordsLossOnFailure` distinguishes the two callers. A fresh click that
    /// fails is just a refusal — the channel is whatever it was. A *re-solve* of
    /// a repair the record already claims is different: failing there means the
    /// file says this channel is repaired and it is not, so the channel goes
    /// back to bad and the loss is remembered (ROADMAP RW-1 item 3).
    @discardableResult
    func interpolate(
        _ index: Int,
        in signal: MFFSignalData,
        updatesStatus: Bool = true,
        recordsLossOnFailure: Bool = false
    ) -> (message: String, isError: Bool) {
        if updatesStatus {
            channelStatusMessage = nil
            channelStatusIsError = false
        }
        // One solver for the click, replay, batch, and re-derivation — the
        // parity ROADMAP RW-1 item 3 asks for is a property of there being a
        // single implementation, not of two being carefully matched.
        let outcome = ChannelInterpolationSolver.solve(
            target: index,
            in: signal,
            bad: channels.bad,
            alreadyInterpolated: Set(channels.interpolated.keys),
            positions: electrodeGeometry?.positions ?? [:]
        )

        let solution: ChannelInterpolationSolver.Solution
        switch outcome {
        case .success(let value):
            solution = value
        case .failure(let failure):
            let message = failure.message
            if recordsLossOnFailure {
                channels.recordInterpolationLoss(target: index, reason: message)
            }
            if updatesStatus {
                channelStatusMessage = message
                channelStatusIsError = true
            }
            return (message, true)
        }
        let indices = solution.indices
        let weights = solution.weights.map(Double.init)

        channels.setInterpolation(
            target: index,
            replacement: solution.replacement,
            sourceIndices: solution.indices,
            sourceWeights: solution.weights
        )
        channels.bad.remove(index)
        let message = "Interpolated Ch \(index + 1) from \(indices.count) neighbors."
        if updatesStatus {
            channelStatusMessage = message
            channelStatusIsError = false
        }
        artifactVM.detectionRefreshToken += 1

        // Averaging is linear, so applying the SAME interpolation weights to the
        // already-averaged epoched signal's other channels reproduces exactly
        // what re-running PSA after interpolating would have produced — patch it
        // in place instead of discarding the averages (invalidateEpochsForSignalChange).
        // NOTE: `segmentedEpochSignal` is NOT a reliable "on-disk pre-segmented
        // file" signal — PSAEpochingViews.applyPSA sets it on every in-app PSA
        // run too (as a raw-epochs cache), so gating on it here was wrong: it
        // made this branch never fire after any normal PSA apply, silently
        // falling through to invalidateEpochsForSignalChange() every time
        // (previously masked; surfaced once something else called interpolate()
        // right after an Apply, e.g. the bad-channel escalation feature).
        if reinterpolateEpochSignals(index, indices: indices, weights: weights) {
            // Epoch caches patched in place — segmentation/averages remain intact.
            if let matrix = epoching.decisionMatrix {
                matrix.recordingInterpolatedChannels = Set(channels.interpolated.keys)
                epoching.decisionMatrixNeedsRefresh = true
                if epoching.showsDecisionMatrix {
                    averageCurrentEpochs()
                }
            }
        } else {
            invalidateEpochsForSignalChange()
        }
        return (message, false)
    }

    /// Re-derives channel `index` in **both** epoch caches — the averaged
    /// `epochedSignal` and the pre-average `segmentedEpochSignal` — using the
    /// SAME per-source weights just computed for the continuous signal, so an
    /// interpolation doesn't force re-running PSA.
    ///
    /// All or nothing, deliberately (ROADMAP RW-1 item 3). Patching only the
    /// averages left the raw-epoch cache holding the *un*-repaired channel, and
    /// that cache is what Single Trial Analysis reads — so the butterfly plot
    /// and the per-trial view disagreed about the same channel, with neither
    /// saying which one had been repaired. Returns false when any existing cache
    /// cannot be patched (no result yet, or a mismatched channel layout), and
    /// the caller invalidates instead: recomputing is slow, but a cache that
    /// half-agrees with the signal is wrong.
    private func reinterpolateEpochSignals(_ index: Int, indices: [Int], weights: [Double]) -> Bool {
        guard epoching.epochedSignal != nil || epoching.segmentedEpochSignal != nil else {
            return false
        }

        var patchedAverage: MFFSignalData?
        if let epoched = epoching.epochedSignal {
            guard let patched = reinterpolating(epoched, channel: index, indices: indices, weights: weights)
            else { return false }
            patchedAverage = patched
        }

        var patchedSegments: MFFSignalData?
        if let segmented = epoching.segmentedEpochSignal {
            guard let patched = reinterpolating(segmented, channel: index, indices: indices, weights: weights)
            else { return false }
            patchedSegments = patched
        }

        if let patchedAverage { epoching.epochedSignal = patchedAverage }
        if let patchedSegments { epoching.segmentedEpochSignal = patchedSegments }
        return true
    }

    /// `signal` with channel `index` replaced by the weighted sum of its donors,
    /// or nil when the layout doesn't match. Pure — the caller decides whether
    /// to commit, which is what lets the two caches move together.
    private func reinterpolating(
        _ signal: MFFSignalData, channel index: Int, indices: [Int], weights: [Double]
    ) -> MFFSignalData? {
        guard signal.data.indices.contains(index),
              indices.allSatisfy({ signal.data.indices.contains($0) })
        else { return nil }

        let length = signal.data[index].count
        var series = [Float](repeating: 0, count: length)
        for (channelIndex, weight) in zip(indices, weights) {
            let source = signal.data[channelIndex]
            guard source.count == length else { return nil }
            vDSP.add(multiplication: (source, Float(weight)), series, result: &series)
        }
        var newData = signal.data
        newData[index] = series
        return signal.replacingSamples(newData)
    }

    /// Interpolated channels are derived from the source data, so they go stale
    /// when the gradient/filter pipeline changes.
    /// Interactive entry point for the shared cascade. See `PipelineInvalidation`.
    func invalidateInterpolations() {
        PipelineInvalidation.interpolations(store: recordingStore)
    }

    /// Interactive entry point for the **base-signal** cascade — the one every
    /// stage that replaces the signal underneath ICA must use.
    ///
    /// Four sites used to assemble this by hand from the primitives (gradient
    /// apply and clear, CWL apply and disable). They agreed with
    /// `PipelineInvalidation.downstreamOfBaseSignalChange` on the caches and
    /// disagreed on the variance ledger: the headless path cleared the
    /// `icaClean`/`artifactClean` accounts, the interactive one left them, so an
    /// export after an interactive gradient correction could carry a variance
    /// line describing cleaning that had just been invalidated. Assembling the
    /// cascade at a call site is what produces that class of divergence, so
    /// there is one interactive entry point and no primitives-based recipe.
    ///
    /// `clearsICA` is false only when ICA itself is the stage that just ran.
    func invalidateDownstreamOfBaseSignalChange(clearsICA: Bool = true) {
        PipelineInvalidation.downstreamOfBaseSignalChange(
            store: recordingStore,
            ica: ica,
            filter: filter,
            artifactVM: artifactVM,
            template: template,
            epoching: epoching,
            segHealth: segHealth,
            clearsICA: clearsICA
        )
    }

    /// Invalidate the recording session, request task cancellation and release recording-specific state.
    private func tearDownRecordingSessionForClose() {
        recordingSessionID = UUID()
        cancelInFlightRecordingTasks()
        clearRecordingStateForClose()
        recording.tearDownForClose()
    }

    /// Request cancellation of outstanding work and invalidate history rebuild ownership.
    /// Task cancellation is cooperative; clearing a handle does not itself wait for its worker to exit.
    private func cancelInFlightRecordingTasks() {
        wica.cancel()
        waveletExplorerTask?.cancel()
        waveletExplorerTask = nil
        topographyTask?.cancel()
        topographyTask = nil
        artifactTemplateTask?.cancel()
        artifactTemplateTask = nil
        waveletReductionTask?.cancel()
        waveletReductionTask = nil
        artifactCleaningTask?.cancel()
        artifactCleaningTask = nil
        icaTask?.cancel()
        icaTask = nil
        icaRemovalTask?.cancel()
        icaRemovalTask = nil
        psaTask?.cancel()
        psaTask = nil
        filterTask?.cancel()
        filterTask = nil
        gradientTask?.cancel()
        gradientTask = nil
        replayTask?.cancel()
        replayTask = nil
        mffExportTask?.cancel()
        mffExportTask = nil
        bcgTask?.cancel()
        bcgTask = nil
        bcgRefinementTask?.cancel()
        bcgRefinementTask = nil
        saccadicSpike.detectionTask?.cancel()
        saccadicSpike.detectionTask = nil
        corneoRetinal.analysisTask?.cancel()
        corneoRetinal.analysisTask = nil
        movementPCA.analysisTask?.cancel()
        movementPCA.analysisTask = nil
        muscleBSSCCA.analysisTask?.cancel()
        muscleBSSCCA.analysisTask = nil
        artifactIdentityRefreshTask?.cancel()
        artifactIdentityRefreshTask = nil
        historyReDeriveTask?.cancel()
        historyReDeriveTask = nil
        // Disown it as well: a rebuild that reaches its end after the file is
        // gone must not restore itself into the reused view models.
        recordingStore.historyReDeriveRunner.invalidate()
        isReDerivingHistory = false

        filter.cancelInFlightWork()
        chanHealth.resetForClose()
        segHealth.resetForClose()
        eegAnalysis.resetForClose()
        rhythmicityExplorer.resetForClose()
    }

    /// Release model results, selections, caches and window registrations when closing a recording.
    private func clearRecordingStateForClose() {
        removeOptionKeyMonitor()
        // Another window's compare sheet must not be able to reach a signal
        // this window is about to release.
        WindowComparisonRegistry.shared.unregister(id: recording.id)
        showsWindowComparison = false

        filter.resetForClose()
        ica.resetForClose()
        gradient.resetForClose()
        artifactVM.resetForClose()
        template.resetForClose()
        saccadicSpike.resetForClose()
        corneoRetinal.resetForClose()
        movementPCA.resetForClose()
        muscleBSSCCA.resetForClose()
        wavelet.resetForClose()
        wica.resetForClose()
        epoching.resetForClose()
        singleTrial.resetForClose()
        bcg.resetForClose()
        ecg.resetForClose()
        eegAnalysis.resetForClose()
        rhythmicityExplorer.resetForClose()
        chanHealth.resetForClose()
        segHealth.resetForClose()

        segmentedEpochSignal = nil
        segmentedEpochSegments = []
        syntheticPNSChannels = []
        displayedEventsCache = .empty
        eventTrackSourceSummary = .empty
        selectedEventID = nil
        highlightedArtifactEvent = nil
        selectedEventCodes.removeAll()
        topomapSample = nil
        selectedSampleRange = nil
        dragSelectionStartSample = nil
        dragSelectionEndSample = nil
        eventTrackContextSample = nil
        waveformHoverInfo = nil
        lastWaveformClick = nil
        waveformContentMinX = 0

        detectsEyeBlinkArtifacts = false
        detectsEyeMovementArtifacts = false
        blinkChannelOverrideText = ""
        movementChannelOverrideText = ""

        waveletExplorer.resetForClose()

        statusHistory = []
        lastRecordedStatusBySource = [:]
        showsStatusHistory = false
        showsRecentProcessingHistory = false
        showsPhysioChannels = true
        physioRanges = []
        physioScaleFactors = [:]
        physioMaxScaledChannels = []
        physioFlippedPolarity = []
        physioChannelRenames = [:]
        physioRenameTarget = nil
        physioRenameText = ""

        channels.hidden.removeAll()
        channels.bad.removeAll()
        channels.removeAllInterpolations()
        recordingStore.interpolatedSignalResolver.reset()
        channels.clearHealthResults()
        channels.showsHealth = false
        channels.healthRefreshToken = 0
        channels.healthWaveletToken = 0
        electrodeGeometry = nil
        channelStatusMessage = nil
        channelStatusIsError = false
        showsChannelGoodnessSettings = false
        mffExportStatusMessage = nil
        isExportingMFF = false
    }

    /// Shown while `reDeriveHistory` rebuilds an evicted node — a slow
    /// re-derivation on a large recording should read as work, not a hang.
    @ViewBuilder
    var reDerivingBanner: some View {
        if isReDerivingHistory {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Rebuilding this point in the history…")
                    .font(.callout)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator))
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Clear the listed derived results, detections and dependent epoch/interpolation state.
    /// Keep analysis settings so the user can run the operations again.
    func resetToOriginalData() {
        // Derived signals.
        filter.output = nil
        filter.pnsOutput = nil
        filter.pnsInputSignalType = nil
        ica.cleanedSignal = nil
        ica.decomposition = nil
        gradient.correctedSignal = nil
        gradient.correctedPNSSignal = nil
        artifactVM.cleanedSignal = nil
        artifactVM.cleaningIsEnabled = true
        wavelet.reducedSignal = nil
        wavelet.artifact = nil
        wavelet.result = nil
        wavelet.isEnabled = true
        wavelet.bandVarianceRetained = nil
        wavelet.statusMessage = nil
        wavelet.candidates = []
        wavelet.selectedCandidateID = nil

        // Artifact detection + templates.
        artifactVM.events = []
        template.result = nil
        template.definedArtifacts = []
        artifactVM.cleaningSummaries = []
        artifactVM.cleaningProgress = nil
        template.obsVarianceReportCache.removeAll()
        epoching.skippedDefinedArtifactIDs.removeAll()
        epoching.knownArtifactIDsForRejection.removeAll()
        detectsEyeBlinkArtifacts = false
        detectsEyeMovementArtifacts = false
        ecg.isEnabled = false
        ecg.selectedPNSChannels.removeAll()
        ecg.proxyChannels = ""
        template.selectedChannel = nil
        template.clickedChannel = nil
        template.selectionRange = nil
        template.definedArtifactID = nil
        saccadicSpike.result = nil
        saccadicSpike.definedArtifactID = nil
        corneoRetinal.result = nil
        corneoRetinal.definedArtifactID = nil
        movementPCA.result = nil
        movementPCA.statusMessage = nil
        movementPCA.definedArtifactID = nil
        muscleBSSCCA.result = nil
        muscleBSSCCA.statusMessage = nil
        muscleBSSCCA.definedArtifactID = nil

        // Status messages and progress.
        filter.statusMessage = nil
        filter.statusIsError = false
        ica.statusMessage = nil
        artifactVM.statusMessage = nil
        template.statusMessage = nil
        artifactVM.cleaningStatusMessage = nil
        gradient.statusMessage = nil
        epoching.statusMessage = nil
        channelStatusMessage = nil
        chanHealth.statusMessage = nil
        segHealth.statusMessage = nil
        if eegAnalysis.isRunning {
            eegAnalysis.cancel()
        }
        eegAnalysis.result = nil
        eegAnalysis.statusMessage = nil
        eegAnalysis.progress = 0
        ica.lastReconstructionDebugReport = nil

        // Interpolations, epochs, and the dependent selection/topomap state.
        invalidateInterpolations()
        channels.clearHealthResults()
        chanHealth.signature = nil
        invalidateEpochsForSignalChange()

        // Force artifact overlays and downstream views to rebuild from the base.
        artifactVM.detectionRefreshToken += 1
    }

    /// Interactive entry point for the shared cascade. See `PipelineInvalidation`.
    func invalidateEpochsForSignalChange() {
        PipelineInvalidation.epochsAndDerived(
            epoching: epoching,
            segHealth: segHealth,
            selection: recordingStore.selection
        )
    }

    // MARK: - SwiftData markers

    /// Insert a user marker in SwiftData using the selected sample’s time in this recording.
    private func addMarker(atSample sample: Int, in signal: MFFSignalData) {
        let time = signal.samplingRate > 0 ? Double(sample) / signal.samplingRate : 0
        modelContext.insert(UserMarker(packageName: recording.packageName, timeSeconds: time))
    }

    // MARK: - Keyboard state

    /// Option (⌥) is the app's interaction modifier: held, it reveals the jump
    /// slider, the per-sample hover badge, the event-stack chooser, and the
    /// topomap colour-scale controls. Option rather than Command because
    /// Command-click is already claimed by the system for list/table
    /// multi-selection, and ⌥ is the conventional macOS "alternate action".
    private func installOptionKeyMonitor() {
        guard optionKeyMonitor == nil else { return }
        isOptionKeyPressed = NSEvent.modifierFlags.contains(.option)
        optionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            let optionIsPressed = event.modifierFlags.contains(.option)
            isOptionKeyPressed = optionIsPressed
            if !optionIsPressed {
                waveformHoverInfo = nil
            }
            return event
        }
    }

    /// Remove the Option-key observer and clear modifier-dependent hover state.
    private func removeOptionKeyMonitor() {
        if let optionKeyMonitor {
            NSEvent.removeMonitor(optionKeyMonitor)
        }
        optionKeyMonitor = nil
        isOptionKeyPressed = false
        waveformHoverInfo = nil
    }

    // MARK: - Geometry helpers

    /// Calculate plot width from sample count, drawing stride and zoom, with a 600-point minimum.
    func plotWidth(for signal: MFFSignalData) -> CGFloat {
        let sampleCount = signal.data.first?.count ?? 0
        let displayedPoints = max(sampleCount / displaySampleStride(for: signal), 1)
        return max(CGFloat(displayedPoints) * CGFloat(timeScale), 600)
    }

    /// Target plotted samples per second implied by the reference drawing stride and rate.
    private var targetDisplaySamplesPerSecond: Double {
        referenceDisplaySampleRate / Double(referenceDisplaySampleStride)
    }

    /// Choose a display stride from this signal’s sampling rate.
    func displaySampleStride(for signal: MFFSignalData) -> Int {
        displaySampleStride(for: signal.samplingRate)
    }

    /// Delegates to `WaveformScaleUnits`, which is also what the µV/mm and mm/s
    /// readouts use. Two copies of this rounding would let the stated sweep
    /// speed drift from the drawn one — and because the stride is an integer,
    /// that drift is up to 25% rather than a rounding wobble.
    func displaySampleStride(for samplingRate: Double) -> Int {
        guard samplingRate > 0 else { return referenceDisplaySampleStride }
        return WaveformScaleUnits.displaySampleStride(samplingRate: samplingRate)
    }

    /// Round finite geometry measurements to a fixed quantum to suppress tiny layout updates.
    private func quantizedGeometryValue(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        return (value / geometryUpdateQuantum).rounded() * geometryUpdateQuantum
    }

    /// Update the global plot origin only after it moves by at least one geometry quantum.
    private func updateWaveformContentMinX(_ newValue: CGFloat) {
        let nextValue = quantizedGeometryValue(newValue)
        guard abs(waveformContentMinX - nextValue) >= geometryUpdateQuantum else { return }
        waveformContentMinX = nextValue
    }

    /// Accept meaningful viewport changes and synchronize the jump slider with the resulting scroll fraction.
    private func updateHorizontalViewport(_ viewport: HorizontalViewport, plotWidth: CGFloat) {
        let nextOffset = max(viewport.offsetX, 0)
        let nextWidth = max(viewport.width, 1)
        let offsetChanged = abs(horizontalOffset - nextOffset) >= geometryUpdateQuantum
        let widthChanged = abs(horizontalViewportWidth - nextWidth) >= geometryUpdateQuantum
        guard offsetChanged || widthChanged else { return }

        if offsetChanged {
            horizontalOffset = nextOffset
        }
        if widthChanged {
            horizontalViewportWidth = nextWidth
        }

        let resolvedOffset = offsetChanged ? nextOffset : horizontalOffset
        let resolvedWidth = widthChanged ? nextWidth : horizontalViewportWidth
        let maxOffset = horizontalMaximumOffset(for: plotWidth, viewportWidth: resolvedWidth)
        let nextJumpValue = maxOffset > 0 ? Double(resolvedOffset / maxOffset) : 0
        updateHorizontalJumpValueFromScroll(nextJumpValue)
    }

    /// Maximum horizontal scroll distance, floored at zero when the plot fits.
    private func horizontalMaximumOffset(
        for plotWidth: CGFloat,
        viewportWidth: CGFloat? = nil
    ) -> CGFloat {
        max(plotWidth - (viewportWidth ?? horizontalViewportWidth), 0)
    }

    /// Keeps the slider visually pinned at zero when the plot already fits in
    /// the viewport. A plain `$horizontalJumpValue` binding lets the thumb move
    /// even though the resulting scroll offset is always zero.
    private func horizontalJumpBinding(plotWidth: CGFloat) -> Binding<Double> {
        Binding(
            get: {
                horizontalMaximumOffset(for: plotWidth) > geometryUpdateQuantum
                    ? horizontalJumpValue
                    : 0
            },
            set: { newValue in
                guard !isSyncingSliderFromScroll else { return }
                let maxOffset = horizontalMaximumOffset(for: plotWidth)
                guard maxOffset > geometryUpdateQuantum else {
                    updateHorizontalJumpValueFromScroll(0)
                    horizontalScrollPosition.scrollTo(x: 0)
                    return
                }
                let clamped = min(max(newValue, 0), 1)
                horizontalJumpValue = clamped
                horizontalScrollPosition.scrollTo(x: CGFloat(clamped) * maxOffset)
            }
        )
    }

    /// Update the jump slider from scrolling while guarding against slider-to-scroll feedback.
    private func updateHorizontalJumpValueFromScroll(_ newValue: Double) {
        guard newValue.isFinite else { return }
        let clamped = min(max(newValue, 0), 1)
        guard abs(horizontalJumpValue - clamped) >= jumpSliderUpdateQuantum else { return }
        // The same position has two editors: scrolling and the jump slider. Mark this
        // as a scroll-originated update so the binding does not send it back as a new scroll.
        isSyncingSliderFromScroll = true
        horizontalJumpValue = clamped
        isSyncingSliderFromScroll = false
    }

    /// Visible content range plus a 15% viewport buffer on either side for rendering.
    var visibleHorizontalRange: ClosedRange<CGFloat> {
        let buffer = horizontalViewportWidth * 0.15
        let lower = max(horizontalOffset - buffer, 0)
        let upper = horizontalOffset + horizontalViewportWidth + buffer
        return lower...upper
    }

    /// Convert plot x to the nearest original sample and clamp it to the signal’s bounds.
    func sampleIndex(forContentX x: CGFloat, in signal: MFFSignalData) -> Int {
        let sampleCount = signal.data.first?.count ?? 1
        let plottedIndex = x / max(CGFloat(timeScale), 0.001)
        let sample = Int((plottedIndex * CGFloat(displaySampleStride(for: signal))).rounded())
        return min(max(sample, 0), max(sampleCount - 1, 0))
    }

    /// Convert an original sample index into zoomed plot-content x coordinates.
    func contentX(forSample sample: Int, in signal: MFFSignalData) -> CGFloat {
        (CGFloat(sample) / CGFloat(displaySampleStride(for: signal))) * CGFloat(timeScale)
    }

    /// Read one value per channel for a nonnegative sample; short channels contribute zero.
    func topomapValues(at sample: Int, in signal: MFFSignalData) -> [Double] {
        signal.data.map { channel in
            sample < channel.count ? Double(channel[sample]) : 0
        }
    }

    /// Select an event and scroll its onset toward the viewport center, clamped to plot bounds.
    func jumpToEvent(_ event: MFFEvent, in signal: MFFSignalData) {
        selectedEventID = event.id
        let plotWidth = plotWidth(for: signal)
        // Onset, not `beginTimeSeconds`: jumping should land at the start of
        // the event whichever convention stamped it, rather than mid-event for
        // centered sources and at the edge for onset ones.
        let targetSample = Int((event.onsetTimeSeconds * signal.samplingRate).rounded())
        let targetX = contentX(forSample: targetSample, in: signal)
        let viewportCenter = max(horizontalViewportWidth / 2, 1)
        let maxOffset = max(plotWidth - horizontalViewportWidth, 0)
        let clampedOffset = min(max(targetX - viewportCenter, 0), maxOffset)

        isSyncingSliderFromScroll = true
        horizontalJumpValue = maxOffset > 0 ? Double(clampedOffset / maxOffset) : 0
        isSyncingSliderFromScroll = false
        horizontalScrollPosition.scrollTo(x: clampedOffset)
    }

    /// Select an on-screen marker without scrolling and toggle its duration highlight.
    private func selectEventFromTrack(_ event: MFFEvent, color: Color, in signal: MFFSignalData) {
        // Marks the row selected in the events list (line 2101) without
        // scrolling the waveform — the flag being clicked is on-screen by
        // definition, so recentering on it here was pure unwanted jitter.
        // Jumping to an (possibly off-screen) event from the events *list*
        // still goes through `jumpToEvent` directly (see the `List` row
        // button above) and is unaffected by this.
        selectedEventID = event.id
        // Toggle: selecting the highlighted flag again clears it. Any event
        // carrying a duration gets a band, drawn over the span its own
        // `timeAnchor` implies — so an onset-stamped event's band runs forward
        // from the flag and a centered or peak-stamped one's straddles it.
        if highlightedArtifactEvent?.id == event.id {
            highlightedArtifactEvent = nil
        } else if isHighlightableSpanEvent(event) {
            highlightedArtifactEvent = event
            highlightedArtifactColor = color
        } else {
            highlightedArtifactEvent = nil
        }
    }

    /// Select a health-result interval and center that interval within the horizontal viewport.
    func jumpToSegment(_ result: SegmentHealthResult) {
        guard let signal = currentSegmentHealthSignal(),
              let sampleCount = signal.data.first?.count,
              sampleCount > 0 else {
            return
        }

        let lower = min(max(result.startSample, 0), sampleCount - 1)
        let upper = min(max(result.endSample, lower), sampleCount - 1)
        selectedSampleRange = lower...upper
        dragSelectionStartSample = nil
        dragSelectionEndSample = nil
        selectedEventID = nil

        let plotWidth = plotWidth(for: signal)
        let segmentCenterX = (contentX(forSample: lower, in: signal) + contentX(forSample: upper + 1, in: signal)) / 2
        let viewportCenter = max(horizontalViewportWidth / 2, 1)
        let maxOffset = max(plotWidth - horizontalViewportWidth, 0)
        let clampedOffset = min(max(segmentCenterX - viewportCenter, 0), maxOffset)

        isSyncingSliderFromScroll = true
        horizontalJumpValue = maxOffset > 0 ? Double(clampedOffset / maxOffset) : 0
        isSyncingSliderFromScroll = false
        horizontalScrollPosition.scrollTo(x: clampedOffset)
    }

    /// Kept here because `MFFExportFlowViews` and `WaveletArtifactExplorerViews`
    /// also call it; delegates to the panel's implementation so the two cannot
    /// drift apart.
    func formattedEventTime(_ seconds: Double) -> String {
        EventsPanelView.formattedEventTime(seconds)
    }

    /// Group events by the current PSA field and build searchable summaries ordered by count.
    /// The artifact rate label uses event count divided by the last event’s recording time.
    func groupedPSAEventSummaries(_ events: [MFFEvent]) -> [EventSummary] {
        Dictionary(grouping: events, by: psaSegmentValue(for:))
            .map { value, groupedEvents in
                let distinctCodes = Set(groupedEvents.map(\.code)).sorted()
                let searchFields = psaSearchFields(for: value, events: groupedEvents)
                let searchText = psaSearchText(fields: searchFields)
                let detail: String?
                switch epoching.segmentField {
                case .code:
                    let labels = Set(groupedEvents.compactMap(\.label)).sorted()
                    detail = labels.isEmpty ? nil : "Labels: \(labels.prefix(3).joined(separator: ", "))\(labels.count > 3 ? "..." : "")"
                case .label:
                    detail = distinctCodes.count == 1 ? "Code: \(distinctCodes[0])" : "\(distinctCodes.count) codes"
                case .artifact:
                    let duration = groupedEvents.last.map { $0.beginTimeSeconds } ?? 0
                    let bpm = duration > 0 ? String(format: "%.0f bpm avg", Double(groupedEvents.count) / duration * 60) : nil
                    detail = bpm
                }
                return EventSummary(
                    code: value,
                    count: groupedEvents.count,
                    detail: detail,
                    searchText: searchText,
                    searchFields: searchFields
                )
            }
            .sorted { lhs, rhs in
                lhs.count == rhs.count
                    ? lhs.code.localizedStandardCompare(rhs.code) == .orderedAscending
                    : lhs.count > rhs.count
            }
    }

    /// Keep summaries matching every search term; an empty query preserves all summaries.
    func filteredPSAEventSummaries(_ summaries: [EventSummary]) -> [EventSummary] {
        let filters = psaSearchFilters(from: epoching.eventSearchText)
        guard !filters.isEmpty else { return summaries }

        return summaries.filter { summary in
            filters.allSatisfy { filter in
                psaSummary(summary, matches: filter)
            }
        }
    }

    /// Match a search term case-insensitively against one named field or the combined search text.
    private func psaSummary(_ summary: EventSummary, matches filter: PSAEventSearchFilter) -> Bool {
        let needle = filter.value.lowercased()
        guard !needle.isEmpty else { return true }
        if let field = filter.field {
            return summary.searchFields[field]?.lowercased().contains(needle) == true
        }
        return summary.searchText.lowercased().contains(needle)
    }

    /// Parse whitespace-separated terms, consuming additional tokens for field/value expressions.
    /// Plain terms search all fields; this parser does not implement quoted multiword phrases.
    private func psaSearchFilters(from query: String) -> [PSAEventSearchFilter] {
        let tokens = query
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        var filters: [PSAEventSearchFilter] = []
        var index = 0

        while index < tokens.count {
            let token = tokens[index]
            if let filter = psaFieldFilter(
                from: token,
                nextToken: tokens.indices.contains(index + 1) ? tokens[index + 1] : nil,
                followingToken: tokens.indices.contains(index + 2) ? tokens[index + 2] : nil
            ) {
                filters.append(filter.filter)
                index += filter.consumedTokenCount
                continue
            }
            filters.append(PSAEventSearchFilter(field: nil, value: token))
            index += 1
        }

        return filters.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Recognize field:value and spaced colon variants, returning how many tokens were consumed.
    private func psaFieldFilter(
        from token: String,
        nextToken: String?,
        followingToken: String?
    ) -> (filter: PSAEventSearchFilter, consumedTokenCount: Int)? {
        if let colon = token.firstIndex(of: ":") {
            let key = String(token[..<colon])
            let value = String(token[token.index(after: colon)...])
            guard let field = PSAEventSearchField(alias: key) else { return nil }
            if !value.isEmpty {
                return (PSAEventSearchFilter(field: field, value: value), 1)
            }
            guard let nextToken else { return nil }
            return (PSAEventSearchFilter(field: field, value: nextToken), 2)
        }

        guard let field = PSAEventSearchField(alias: token),
              let nextToken,
              nextToken.hasPrefix(":") else {
            return nil
        }
        let value = String(nextToken.drop(while: { $0 == ":" }))
        if !value.isEmpty {
            return (PSAEventSearchFilter(field: field, value: value), 2)
        }
        guard let followingToken else { return nil }
        return (PSAEventSearchFilter(field: field, value: followingToken), 3)
    }

    /// Collect searchable event metadata by field, including the group’s selected segment value.
    private func psaSearchFields(for segmentValue: String, events: [MFFEvent]) -> [PSAEventSearchField: String] {
        var values: [PSAEventSearchField: [String]] = [
            .code: [],
            .label: [],
            .description: [],
            .cell: [],
            .source: []
        ]
        switch epoching.segmentField {
        case .code:
            values[.code, default: []].append(segmentValue)
        case .label:
            values[.label, default: []].append(segmentValue)
        case .artifact:
            values[.code, default: []].append(segmentValue)
        }
        for event in events {
            values[.code, default: []].append(event.code)
            if let label = event.label { values[.label, default: []].append(label) }
            if let description = event.eventDescription { values[.description, default: []].append(description) }
            if let cell = event.cell { values[.cell, default: []].append(cell) }
            values[.source, default: []].append(event.sourceFile)
        }
        return values.mapValues { $0.joined(separator: " ") }
    }

    /// Combine nonempty search fields in enum order, prefixing each with its field name.
    private func psaSearchText(fields: [PSAEventSearchField: String]) -> String {
        var values: [String] = []
        for field in PSAEventSearchField.allCases {
            guard let text = fields[field], !text.isEmpty else { continue }
            values.append("\(field.rawValue): \(text)")
        }
        return values.joined(separator: " ")
    }

    /// Choose the PSA grouping value, falling back from a missing event label to its code.
    func psaSegmentValue(for event: MFFEvent) -> String {
        switch epoching.segmentField {
        case .code:
            return event.code
        case .label:
            return event.label ?? event.code
        case .artifact:
            return event.code
        }
    }

    /// Toggle membership of one event code in the selected-code set.
    private func toggleEventCode(_ code: String) {
        if selectedEventCodes.contains(code) {
            selectedEventCodes.remove(code)
        } else {
            selectedEventCodes.insert(code)
        }
    }
}

private extension View {
    /// Renders a toolbar button as solid blue (`borderedProminent`) when its
    /// feature is active, and as a plain bordered button otherwise.
    @ViewBuilder
    func activeToggle(_ isActive: Bool) -> some View {
        if isActive {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}

extension Array {
    /// Return nil for an out-of-bounds array index instead of trapping.
    nonisolated subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension String {
    /// Treat an empty string as absent; whitespace-only strings remain unchanged.
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
