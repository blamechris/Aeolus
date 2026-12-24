/// Where the observations on screen (RPM, temperature) were read from.
///
/// ADR 0006: observations "may come from either source, but are labelled with their
/// provenance". This is the label's data, kept apart from `ControlSource` on purpose. Control
/// claims are withdrawn the moment the helper's snapshot is no longer licensed, but the RPM
/// and temperatures of that snapshot stay on screen until a read replaces them (a failed
/// direct read leaves them, see `PollingViewModel.show`). Those readings are still the
/// helper's, whatever `controlSource` has become, so deriving this from `controlSource` would
/// name the wrong source.
enum ReadingSource: Equatable, Sendable {
    /// Nothing has been read yet, so there is no source to name.
    case none
    /// Taken from the helper's snapshot: the app made no SMC read for them.
    case helperSnapshot
    /// Read by the app's own `SensorProvider`: the only source in a build with no helper.
    case directRead
}
