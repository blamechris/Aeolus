import AppKit
import SwiftUI

/// The menu bar item's dropdown: every selected readout in full, plus honest status text
/// and a way to quit.
///
/// No control affordance here. The app's one control, Auto and 50 / 75 / 100 % for all fans, is in
/// the main window (`FanListView`, #153's PR 6b) and nowhere else: a lease taken from this panel
/// would be released by no window event, because the panel is not a control window
/// (`AppWindow.isControlWindow`). Adding a control here means revisiting that default first.
struct MenuBarContentView: View {
    /// The kind of window this view is the root of: the `MenuBarExtra(.window)` panel, which is not
    /// a control window.
    static let window = AppWindow.menuBarPanel

    @ObservedObject var viewModel: MenuBarViewModel

    /// Told when the panel opens and closes, as `window`.
    let composition: AppComposition

    /// `Preferences.temperatureUnit`. Defaults to `.celsius`, preserving this view's
    /// existing rendering for every call site that does not pass one explicitly.
    var temperatureUnit: TemperatureUnit = .celsius

    private var thermalEmergencyBanner: ThermalEmergencyDisplay.Banner? {
        ThermalEmergencyDisplay.banner(
            for: viewModel.thermalEmergency, source: viewModel.controlSource)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let banner = thermalEmergencyBanner {
                thermalEmergencyLine(banner)
            }

            if viewModel.readouts.isEmpty {
                emptyReadoutsView
            } else {
                ForEach(viewModel.readouts) { readout in
                    MenuBarReadoutRow(readout: readout, temperatureUnit: temperatureUnit)
                }
            }

            Divider()

            Text(ReadingSourceDisplay.text(for: viewModel.readingSource))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            controlSourceLine(ControlSourceDisplay.text(for: viewModel.controlSource))

            statusText
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            Button("Quit Aeolus") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(12)
        .frame(minWidth: 240)
        .reportsPresence(as: Self.window, to: composition)
    }

    /// The fan pane's line, in the dropdown: whose report the fans are — with a listed lease's
    /// holder, through the sanitiser — or why nothing is tracked.
    private func controlSourceLine(_ text: ControlSourceDisplay.Text) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(text.headline)
                .font(.caption.weight(.semibold))
            if let detail = text.detail {
                Text(detail)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.secondary)
    }

    /// The same three answers the main window draws, in the dropdown's few words: an
    /// emergency in red, unknown in grey, and nothing when the helper reports none.
    @ViewBuilder
    private func thermalEmergencyLine(_ banner: ThermalEmergencyDisplay.Banner) -> some View {
        switch banner.severity {
        case .emergency:
            Label(banner.compactText, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case .unknown:
            Label(banner.compactText, systemImage: "questionmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Shown when nothing is currently selected — either no fan/sensor has been chosen
    /// yet, or (once `#64` lands a real picker) a user deliberately picked nothing.
    ///
    /// This is this file's deliberate `@available` gate: `ContentUnavailableView` is
    /// macOS 14+ (`SwiftUI`'s own richer replacement for a bare "nothing here" `Text`),
    /// used only where it is actually available — the macOS 13 branch renders the same
    /// message as a plain, styled `Text` instead. Per `CLAUDE.md`, this deployment
    /// floor stays 13; a newer API is opted into per-view, not by raising it. Unlike
    /// `MenuBarExtra(isInserted:content:label:)` (see `AeolusApp`'s documentation for why
    /// that one was avoided entirely), this gate sits in a plain `View`, where
    /// `ViewBuilder`'s `if`/`else` — unlike `SceneBuilder`'s — fully supports branching
    /// on `#available`.
    @ViewBuilder
    private var emptyReadoutsView: some View {
        if #available(macOS 14.0, *) {
            ContentUnavailableView(
                "No Readouts Selected", systemImage: "gauge.with.dots.needle.33percent",
                description: Text("Choose what to show here from Preferences."))
        } else {
            Text("No readouts selected")
                .foregroundStyle(.secondary)
        }
    }

    /// Status text driven entirely by `viewModel.phase`/`.lastUpdated` — never inferred
    /// from whether `readouts` happens to be non-empty, which would conflate "no
    /// readouts selected" with "the last poll failed." See `PollingPhase`'s own
    /// documentation for why that distinction is load-bearing.
    @ViewBuilder
    private var statusText: some View {
        switch viewModel.phase {
        case .notStarted:
            Text("Waiting for first reading\u{2026}")
        case .polling:
            Text("Refreshing\u{2026}")
        case .waitingForHelper:
            Text("Waiting for the helper\u{2026}")
        case .ready:
            if let lastUpdated = viewModel.lastUpdated {
                Text("Updated \(Self.timeFormatter.string(from: lastUpdated))")
            } else {
                Text("Updated")
            }
        case .failed(let error):
            Text(PollingStatusDisplay.lastRefreshFailedLine(error))
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()
}

/// One resolved readout: raw key always visible alongside any label, per `CLAUDE.md`'s
/// rule that a friendly label never stands in for the key it came from.
private struct MenuBarReadoutRow: View {
    let readout: ResolvedMenuBarReadout
    var temperatureUnit: TemperatureUnit = .celsius

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(readout.label ?? readout.key)
                    .font(.body)
                if readout.label != nil {
                    Text(readout.key)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fontDesign(.monospaced)
                }
            }

            Spacer()

            if readout.fanControl?.reportsReclamation == true {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("System reclaimed control of this fan")
            }

            VStack(alignment: .trailing, spacing: 1) {
                Text(displayText)
                    .fontDesign(.monospaced)
                if let controlStateText {
                    Text(controlStateText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The value alone, through `MenuBarReadoutFormatting.value(for:temperatureUnit:)` —
    /// the same seam the strip (`MenuBarLabelView`) formats through, so a temperature (or
    /// any other) reading never shows two different converted values depending on which
    /// view rendered it.
    private var displayText: String {
        MenuBarReadoutFormatting.value(for: readout, temperatureUnit: temperatureUnit)
    }

    /// What this row's control state says, if it has one — see
    /// `MenuBarReadoutFormatting.controlStateSuffix(for:)`. `nil` for every
    /// `.sensor`-sourced readout — `F0Md` picked deliberately via the preferences picker
    /// included — because this only ever reports a *fan's* own mode (a `.fan`-sourced
    /// readout's live control state), never a raw mode/target key being read as an
    /// ordinary sensor. What keeps a picked `F0Md`'s `0` from being misread here is this
    /// row's own label and key, shown above regardless of whether `controlStateText` is
    /// `nil`; per `#249`, this property's own job is narrower — bringing the main
    /// window's fan list's control-state wording to the dropdown for a readout that
    /// already has a real control state to report.
    private var controlStateText: String? {
        MenuBarReadoutFormatting.controlStateSuffix(for: readout)
    }
}
