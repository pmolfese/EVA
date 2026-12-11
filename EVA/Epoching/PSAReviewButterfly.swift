import SwiftUI

/// One selected source epoch. The plotted samples, hit testing and time axis all use
/// the original channel/epoch indices, even when either matrix axis is sorted.
struct PSAReviewButterfly: View {
    let model: PSADecisionMatrixModel
    let epoch: Int
    let onNavigate: (Int?, Int?) -> Void

    private var segment: EpochSegment { model.preparation.segments[epoch] }
    private var signal: MFFSignalData { model.preparation.sourceSignal }

    private var scale: Double {
        let peak = model.preparation.rawEvidence[epoch].compactMap { evidence in
            evidence.map { max(abs($0.minimumMicrovolts), abs($0.maximumMicrovolts)) }
        }.filter(\.isFinite).max() ?? 1
        return max(1, peak * 2.1 * WaveformScaleUnits.traceRowFraction)
    }

    private func choose(_ channel: Int?) {
        if let channel {
            model.selectCell(.init(channelIndex: channel, epochIndex: epoch))
        } else {
            model.selectEpochs([epoch])
        }
        onNavigate(channel, epoch)
    }

    private func name(_ channel: Int) -> String {
        model.reviewChannelName(channel)
    }

    var body: some View {
        let amplitude = scale
        let selected = model.selectedCell?.channelIndex
        let colors = signal.data.indices.map { psaHealthColor(model.integratedGoodness(channel: $0, epoch: epoch)) }
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Source EEG (µV)").font(.caption.weight(.semibold))
                Spacer()
                Picker("Channel", selection: Binding(get: { selected }, set: choose)) {
                    Text("All channels").tag(Int?.none)
                    ForEach(model.orderedChannels, id: \.self) { channel in
                        Text(name(channel)).tag(Optional(channel))
                    }
                }
                .labelsHidden().fixedSize().controlSize(.small)
            }
            ButterflyConditionPlot(
                data: signal.data, segment: segment, hiddenChannels: [], amplitudeScale: amplitude,
                samplingRate: signal.samplingRate, color: .primary, channelName: name,
                onTapChannel: { choose($0) }, channelColors: colors, selectedChannel: selected
            )
            .background { artifactBands }
            .overlay { WaveformVoltageAxisOverlay(amplitudeScale: amplitude).allowsHitTesting(false) }
            .clipped()
            .accessibilityLabel("Epoch \(epoch + 1) butterfly. Green healthy, yellow review, red poor.")
            WaveformTimeAxisView(segment: segment, samplingRate: signal.samplingRate).frame(height: 18)
        }
    }

    private var artifactBands: some View {
        Canvas { context, size in
            let span = Double(segment.endSample - segment.startSample)
            guard span > 0 else { return }
            for artifact in model.preparation.artifactEventsByEpoch[epoch, default: []] {
                let half = max(0, artifact.durationSeconds) / 2
                let center = artifact.relativeTimeSeconds
                func x(_ time: Double) -> CGFloat {
                    (time * signal.samplingRate + Double(segment.stimulusOffsetSamples)) / span * size.width
                }
                let left = max(0, x(center - half))
                let right = min(size.width, x(center + half))
                guard left.isFinite, right.isFinite, left <= right else { continue }
                let band = CGRect(x: left, y: 0, width: max(2, right - left), height: size.height)
                context.fill(Path(band), with: .color(.red.opacity(half > 0 ? 0.15 : 0.5)))
                context.draw(Text(artifact.label).font(.caption2).foregroundColor(.red),
                             at: CGPoint(x: min(left + 2, max(0, size.width - 54)), y: 2), anchor: .topLeading)
            }
        }
        .allowsHitTesting(false)
    }
}

extension PSADecisionMatrixModel {
    func reviewChannelName(_ channel: Int) -> String {
        if let names = preparation.signal.channelNames, names.indices.contains(channel) { return names[channel] }
        return "Ch \(channel + 1)"
    }
}

struct PSAReviewEpochSummary: View {
    let model: PSADecisionMatrixModel
    let epoch: Int

    var body: some View {
        let trial = model.preparation.segments[epoch]
        VStack(alignment: .leading, spacing: 4) {
            Text("Epoch \(epoch + 1) · \(trial.category)").font(.headline)
                .help("Event flag: \(trial.sourceCode)")
            Text("Segment Health \(model.epochGoodness(epoch))% · \(trial.sourceCode)")
                .font(.caption).foregroundStyle(.secondary)
            if let reason = model.rejectionExplanation(for: epoch) {
                Label(reason, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    .accessibilityLabel("Rejected. \(reason)")
            } else {
                Label("Kept for average", systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            Picker("Epoch decision", selection: Binding(
                get: { model.epochOverrides[epoch] ?? .automatic },
                set: { model.setEpochDecision($0, epoch: epoch) }
            )) {
                Text("Auto").tag(PSAEpochDecision.automatic)
                Text("Keep").tag(PSAEpochDecision.keep)
                Text("Reject").tag(PSAEpochDecision.reject)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.small)
        }
        .font(.caption)
    }
}

struct PSARejectedTrialQueue: View {
    @State private var showsChannels = false
    @Bindable var model: PSADecisionMatrixModel
    let onNavigate: (Int?, Int?) -> Void

    private func inspect(_ epoch: Int) {
        let channel = model.selectedCell?.channelIndex
        if let channel { model.selectCell(.init(channelIndex: channel, epochIndex: epoch)) }
        else { model.selectEpochs([epoch]) }
        onNavigate(channel, epoch)
    }

    var body: some View {
        let trials = model.queueEpochs(matching: model.queueFilter)
        let epoch = model.inspectedEpoch
        HSplitView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("Trials", selection: $model.queueFilter) {
                        ForEach(PSATrialQueueFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .help("Filters the queue. Watch includes kept trials with health below 75% or channels marked for interpolation.")
                    Text("\(trials.count)").monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Menu("Sort") {
                        Section("Epochs") {
                            Picker("Epoch order", selection: $model.epochOrder) {
                                ForEach(PSAEpochMatrixOrder.allCases) { order in
                                    Text(order.rawValue).tag(order)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                        Section("Channels") {
                            Picker("Channel order", selection: $model.channelOrder) {
                                ForEach(PSAChannelMatrixOrder.allCases) { order in
                                    Text(order.rawValue).tag(order)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                    }
                    .fixedSize()
                    .help("Trial order: \(model.epochOrder.rawValue)")
                    .accessibilityValue("Epochs: \(model.epochOrder.rawValue), channels: \(model.channelOrder.rawValue)")
                }
                HStack {
                    Text("#").frame(width: 36, alignment: .leading)
                    Text("Condition").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Reason").frame(maxWidth: .infinity, alignment: .leading)
                }.fontWeight(.semibold).padding(.horizontal, 4)
                Divider()
                if trials.isEmpty {
                    Text("No matching trials").foregroundStyle(.secondary)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 1) {
                                ForEach(trials, id: \.self) { index in
                                    Button { inspect(index) } label: {
                                        HStack {
                                            Text("\(index + 1)").monospacedDigit()
                                                .frame(width: 36, alignment: .leading)
                                            Text(model.preparation.segments[index].category)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            Text(model.rejectionReasons(for: index).first ?? model.queueStatus(for: index).rawValue)
                                                .foregroundStyle(model.resolvedEpochDecision(index) == .reject ? Color.red : .secondary)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .lineLimit(1)
                                        .help(model.rejectionReasons(for: index).joined(separator: " · "))
                                        .padding(6).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .background(index == epoch ? Color.accentColor.opacity(0.18) : .clear,
                                                in: RoundedRectangle(cornerRadius: 4))
                                    .id(index)
                                }
                            }
                        }
                        .onChange(of: epoch, initial: true) { _, new in
                            if let new { proxy.scrollTo(new, anchor: .center) }
                        }
                        .onChange(of: model.epochOrder) {
                            if let epoch, trials.contains(epoch) { proxy.scrollTo(epoch, anchor: .center) }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.trailing, 8).frame(minWidth: 205, idealWidth: 235, maxWidth: 270)
            VStack(alignment: .leading, spacing: 8) {
                if let epoch {
                    PSAReviewEpochSummary(model: model, epoch: epoch)
                    PSAReviewButterfly(model: model, epoch: epoch, onNavigate: onNavigate)
                        .frame(minHeight: 65)
                } else {
                    Text("Select a trial or matrix cell to inspect its channels.").foregroundStyle(.secondary)
                    Spacer()
                }
                PSATrialVoltageMatrix(model: model, onNavigate: onNavigate)
                    .frame(minHeight: 75, idealHeight: 122, maxHeight: 200)
                HStack {
                    let ordered = model.orderedEpochs
                    let position = epoch.flatMap { ordered.firstIndex(of: $0) }
                    let matching = Set(trials)
                    let previous = position.flatMap { ordered[..<$0].last(where: matching.contains) }
                    let next = position.map { ordered.dropFirst($0 + 1).first(where: matching.contains) } ?? trials.first
                    if let epoch {
                        Button("Channels…") { showsChannels.toggle() }
                            .popover(isPresented: $showsChannels) {
                                channelList(epoch: epoch).padding(12).frame(width: 350, height: 290)
                            }
                    }
                    if let cell = model.selectedCell {
                        Picker(model.reviewChannelName(cell.channelIndex), selection: Binding(
                            get: { model.cellOverrides[cell] ?? .automatic },
                            set: { model.setCellDecision($0, for: cell) }
                        )) {
                            ForEach(PSACellDecision.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .fixedSize()
                    }
                    Spacer()
                    Button("Previous") { if let previous { inspect(previous) } }.disabled(previous == nil)
                    Button("Next") { if let next { inspect(next) } }.disabled(next == nil)
                }.controlSize(.small)
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.leading, 10)
        }
        .font(.caption)
        .onChange(of: model.queueFilter) { _, filter in
            let matches = model.queueEpochs(matching: filter)
            if let first = matches.first, !matches.contains(where: { $0 == model.inspectedEpoch }) {
                inspect(first)
            }
        }
    }

    private func channelList(epoch: Int) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(model.orderedChannels, id: \.self) { channel in
                    let cell = PSADecisionCellID(channelIndex: channel, epochIndex: epoch)
                    let score = model.integratedGoodness(channel: channel, epoch: epoch)
                    Button {
                        model.selectCell(cell)
                        onNavigate(channel, epoch)
                    } label: {
                        HStack {
                            Circle().fill(psaHealthColor(score)).frame(width: 8, height: 8)
                            Text(model.reviewChannelName(channel))
                            Spacer()
                            Text("Cell health \(score)%").monospacedDigit()
                            Text(model.resolvedCellDecision(cell) == .interpolate ? "Interpolate" : "Keep")
                                .frame(width: 70, alignment: .trailing)
                        }.padding(4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(model.selectedCell == cell ? Color.accentColor.opacity(0.15) : .clear)
                }
            }
        }

    }
}

private struct PSATrialVoltageMatrix: View {
    let model: PSADecisionMatrixModel
    let onNavigate: (Int?, Int?) -> Void

    // Keep the same symmetric scale across selections, filters and sort orders.
    private let limit = 40.0
    private let steps = 32

    var body: some View {
        let channels = model.orderedChannels
        let epochs = model.orderedEpochs
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Channels × Trials").fontWeight(.semibold)
                Spacer()
                Text("Peak µV").foregroundStyle(.secondary)
                Text("−40")
                LinearGradient(colors: [color(-1), .white, color(1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 52, height: 6)
                Text("+40")
            }
            GeometryReader { proxy in
                let grid = CGRect(x: 33, y: 13, width: max(0, proxy.size.width - 39),
                                  height: max(0, proxy.size.height - 28))
                Canvas { context, _ in
                    guard !epochs.isEmpty, !channels.isEmpty, !grid.isEmpty else { return }
                    let dx = grid.width / CGFloat(epochs.count)
                    let dy = grid.height / CGFloat(channels.count)
                    var buckets = Array(repeating: Path(), count: steps * 2 + 1)
                    context.fill(Path(grid), with: .color(.gray))
                    for (column, epoch) in epochs.enumerated() {
                        let x = grid.minX + CGFloat(column) * dx
                        if model.resolvedEpochDecision(epoch) == .reject {
                            context.draw(Text("×").font(.system(size: 9)).foregroundColor(.red),
                                         at: CGPoint(x: x + dx / 2, y: 7))
                        }
                        for (row, channel) in channels.enumerated() {
                            guard let evidence = model.preparation.rawEvidence[epoch][channel] else { continue }
                            let low = evidence.minimumMicrovolts
                            let high = evidence.maximumMicrovolts
                            let peak = abs(low) > abs(high) ? low : high
                            guard peak.isFinite else { continue }
                            let bin = Int((max(-1, min(1, peak / limit)) * Double(steps)).rounded())
                            buckets[bin + steps].addRect(CGRect(x: x, y: grid.minY + CGFloat(row) * dy,
                                                               width: dx, height: dy))
                        }
                    }
                    for (index, path) in buckets.enumerated() where !path.isEmpty {
                        context.fill(path, with: .color(color(Double(index - steps) / Double(steps))),
                                     style: FillStyle(antialiased: false))
                    }
                    let labelFont = Font.system(size: 9).monospacedDigit()
                    for i in stride(from: 0, to: epochs.count, by: max(1, Int(ceil(36 / dx)))) {
                        context.draw(Text("\(epochs[i] + 1)").font(labelFont),
                                     at: CGPoint(x: grid.minX + (CGFloat(i) + 0.5) * dx, y: grid.maxY + 8))
                    }
                    for i in stride(from: 0, to: channels.count, by: max(1, Int(ceil(18 / dy)))) {
                        context.draw(Text(model.reviewChannelName(channels[i])).font(labelFont),
                                     at: CGPoint(x: grid.minX - 3, y: grid.minY + (CGFloat(i) + 0.5) * dy), anchor: .trailing)
                    }
                    if let selected = model.inspectedEpoch, let i = epochs.firstIndex(of: selected) {
                        let rect = CGRect(x: grid.minX + CGFloat(i) * dx, y: grid.minY, width: dx, height: grid.height)
                        context.stroke(Path(rect), with: .color(.indigo), lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { point in
                    guard grid.contains(point), !grid.isEmpty, !channels.isEmpty, !epochs.isEmpty else { return }
                    let row = min(channels.count - 1, Int((point.y - grid.minY) / grid.height * CGFloat(channels.count)))
                    let column = min(epochs.count - 1, Int((point.x - grid.minX) / grid.width * CGFloat(epochs.count)))
                    let channel = channels[row], epoch = epochs[column]
                    model.selectCell(.init(channelIndex: channel, epochIndex: epoch))
                    onNavigate(channel, epoch)
                }
            }
        }
        .help("Signed peak voltage for each channel and trial. Colors saturate at ±40 µV. Click a cell to inspect.")
    }

    private func color(_ value: Double) -> Color {
        let t = abs(value)
        return value < 0
            ? Color(red: 1 - 0.85 * t, green: 1 - 0.70 * t, blue: 1 - 0.18 * t)
            : Color(red: 1 - 0.18 * t, green: 1 - 0.85 * t, blue: 1 - 0.78 * t)
    }
}
