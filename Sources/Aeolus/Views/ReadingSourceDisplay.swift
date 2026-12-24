/// What the sensor pane and the menu bar dropdown say about where their readings came from.
///
/// The fan pane's line (`ControlSourceDisplay`) says whose word the control state is; this says
/// where the numbers were read. Same style: it names the source and claims nothing about the
/// machine. With nothing read yet it names no source, because there is none to name.
enum ReadingSourceDisplay {

    static func text(for source: ReadingSource) -> String {
        switch source {
        case .none:
            return "Nothing has been read yet."
        case .helperSnapshot:
            return "Readings as the helper reports them."
        case .directRead:
            return "Readings taken directly by Aeolus."
        }
    }
}
