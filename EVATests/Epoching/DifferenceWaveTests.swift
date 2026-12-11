import Foundation
import Testing
@testable import EVA

struct DifferenceWaveTests {
    @MainActor
    @Test func unequalConditionsProduceOneShorterEpoch() throws {
        let a = EpochSegment(startSample: 0, endSample: 2, stimulusOffsetSamples: 1,
                             category: "A", sourceCode: "A", sourceTimeSeconds: 0,
                             colorIndex: 0, contributingEpochCount: 6)
        let b = EpochSegment(startSample: 3, endSample: 4, stimulusOffsetSamples: 1,
                             category: "B", sourceCode: "B", sourceTimeSeconds: 0.003,
                             colorIndex: 1, contributingEpochCount: 4)
        let signal = MFFSignalData(
            signalURL: URL(fileURLWithPath: "/test.mff"), signalType: "EEG", numberOfChannels: 2,
            samplingRate: 1000, duration: 0.005, recordingStartTime: nil,
            events: [MFFEvent(id: "B", code: "B", beginTimeSeconds: 0.003, rawBeginTime: "", sourceFile: "")],
            data: [[8, 3, 20, 2, 5], [1, 4, 7, 6, 2]], epochSegments: [a, b],
            isSegmented: true, isAveraged: true
        )

        let result = try #require(DifferenceWaveResult(signal: signal, segmentA: a, segmentB: b, label: "A − B"))
        #expect(result.signal.data == [[6, -2], [-5, 2]])
        #expect(result.signal.duration == 0.002)
        #expect(result.signal.events.isEmpty)
        #expect(result.signal.epochSegments.map(\.id) == [result.segment.id])
        #expect(result.segment.startSample == 0)
        #expect(result.segment.endSample == 1)
        #expect(result.segment.stimulusOffsetSamples == 1)
        #expect(result.segment.contributingEpochCount == 4)
    }
}
