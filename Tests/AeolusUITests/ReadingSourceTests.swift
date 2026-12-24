import FanKit
import Foundation
import Testing

@testable import AeolusUI

/// Which source the readings on screen came from, and what the sensor pane and the menu bar
/// dropdown say about it (#482, ADR 0006: observations are labelled with their provenance).
@Suite("ReadingSource — where the readings on screen came from", .timeLimit(.minutes(1)))
@MainActor
struct ReadingSourceTests {

    typealias Support = SnapshotTestSupport

    @Test("Before any read there is no source to name")
    func nothingReadYet() {
        let viewModel = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(),
            snapshots: HelperSnapshotSource(withoutHelper: .noHelperInThisBuild))

        #expect(viewModel.readingSource == .none)
    }

    /// **Mutation (#482):** in `PollingViewModel.render`, assign `readingSource = .directRead`.
    /// Run: red here.
    @Test("A fresh helper snapshot's readings are the helper's")
    func snapshotReadingsAreTheHelpers() async throws {
        let helper = FakeSnapshotHelper()
        let source = try await Support.freshSource(helper, answering: Support.snapshot())
        let viewModel = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(), snapshots: source)

        await Support.tickEnds(viewModel)

        #expect(viewModel.readingSource == .helperSnapshot)
        await Support.tearDown(source, helper)
    }

    /// **Mutation (#482):** in `PollingViewModel.show`, assign `readingSource = .helperSnapshot`.
    /// Run: red here.
    @Test("With no helper in the build every reading is a direct read")
    func noHelperMeansDirectReads() async {
        let viewModel = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(),
            snapshots: HelperSnapshotSource(withoutHelper: .noHelperInThisBuild))

        await Support.tickEnds(viewModel)

        #expect(viewModel.readingSource == .directRead)
    }

    /// The claims go when the snapshot is no longer licensed; the readings stay until a read
    /// replaces them, and are still the helper's. Deriving the label from `controlSource`
    /// would call them direct.
    @Test("A failed direct read leaves the snapshot's readings, still labelled the helper's")
    func failedDirectReadKeepsTheSource() async throws {
        let helper = FakeSnapshotHelper()
        let source = try await Support.freshSource(helper, answering: Support.snapshot())
        let viewModel = PollingViewModel(
            provider: Support.directProvider(isAvailable: false), clock: FakePollingClock(),
            snapshots: source)

        await Support.tickEnds(viewModel)
        try await Support.report(.invalidated, to: source, from: helper)
        await Support.tickEnds(viewModel)

        #expect(viewModel.phase == .failed(.noSMC))
        #expect(viewModel.controlSource == .notTracked(.helperConnection(.invalidated)))
        #expect(viewModel.readingSource == .helperSnapshot)
        await Support.tearDown(source, helper)
    }

    @Test("A direct read that replaces a snapshot's readings is labelled direct")
    func directReadReplacesSnapshotSource() async throws {
        let helper = FakeSnapshotHelper()
        let source = try await Support.freshSource(helper, answering: Support.snapshot())
        let viewModel = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(), snapshots: source)

        await Support.tickEnds(viewModel)
        try await Support.report(.invalidated, to: source, from: helper)
        await Support.tickEnds(viewModel)

        #expect(viewModel.phase == .ready)
        #expect(viewModel.readingSource == .directRead)
        await Support.tearDown(source, helper)
    }

    @Test("The dropdown mirrors a helper snapshot's source")
    func menuBarMirrorsTheHelperSource() async throws {
        let helper = FakeSnapshotHelper()
        let source = try await Support.freshSource(helper, answering: Support.snapshot())
        let polling = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(), snapshots: source)
        let menuBar = MenuBarViewModel(polling: polling)

        await Support.tickEnds(polling)

        #expect(menuBar.readingSource == .helperSnapshot)
        await Support.tearDown(source, helper)
    }

    @Test("The dropdown mirrors a direct read's source")
    func menuBarMirrorsTheSource() async {
        let polling = PollingViewModel(
            provider: Support.directProvider(), clock: FakePollingClock(),
            snapshots: HelperSnapshotSource(withoutHelper: .noHelperInThisBuild))
        let menuBar = MenuBarViewModel(polling: polling)

        await Support.tickEnds(polling)

        #expect(menuBar.readingSource == .directRead)
    }

    @Test("The two sources, and none, are worded differently, and none claims a source")
    func wording() {
        let helper = ReadingSourceDisplay.text(for: .helperSnapshot)
        let direct = ReadingSourceDisplay.text(for: .directRead)
        let none = ReadingSourceDisplay.text(for: .none)

        #expect(helper == "Readings as the helper reports them.")
        #expect(direct == "Readings taken directly by Aeolus.")
        #expect(none == "Nothing has been read yet.")
        #expect(Set([helper, direct, none]).count == 3)
    }
}
