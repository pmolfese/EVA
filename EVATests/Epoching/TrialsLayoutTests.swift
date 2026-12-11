import AppKit
import SwiftUI
import XCTest
@testable import EVA

@MainActor
final class TrialsLayoutTests: XCTestCase {
    func testAnalysisModeSegmentsFitInsideTrialsWorkspace() throws {
        let waveform = WaveformView(recording: MFFRecording(packageURL: URL(fileURLWithPath: "/tmp/trials.mff")),
                                    userMarkers: [])
        for width: CGFloat in [900, 1800] {
            let bounds = NSRect(x: 0, y: 0, width: width, height: 800)
            let host = NSHostingView(rootView: waveform.singleTrialAnalysisWorkspace())
            host.sizingOptions = []
            let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.frame = bounds
            host.layoutSubtreeIfNeeded()

            func modeControl(in view: NSView) -> NSSegmentedControl? {
                if let control = view as? NSSegmentedControl,
                   control.segmentCount == SingleTrialAnalysisMode.allCases.count { return control }
                return view.subviews.lazy.compactMap { modeControl(in: $0) }.first
            }
            let control = try XCTUnwrap(modeControl(in: host))
            let frame = control.convert(control.bounds, to: host)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, bounds.maxX)
        }
    }
}
