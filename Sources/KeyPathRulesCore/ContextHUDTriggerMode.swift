/// How long the generated Navigation layer stays active after a Leader hold.
public enum ContextHUDTriggerMode: String, CaseIterable, Sendable {
    /// Leave Navigation when the Leader key is released.
    case holdToShow
    /// Keep Navigation for one key after release. The raw name is a stored preference.
    case tapToToggle
}
