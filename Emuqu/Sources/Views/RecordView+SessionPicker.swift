// The Record tab's session-type picker, the chosen-session header and the
// pre-session tag picker.

import SwiftUI

extension RecordView {
    /// Step 1: Session Type Picker (hidden during active sessions)
    @ViewBuilder
    var sessionTypeSection: some View {
        if !isSessionActive {
            RecordSessionSelector(selectedSessionType: $selectedSessionType)
        }
    }

    /// Selected session indicator with "Change" button
    @ViewBuilder
    var selectedSessionSection: some View {
        if selectedSessionType != nil, !isSessionActive {
            RecordSelectedSessionHeader(
                selectedSessionType: selectedSessionType,
                onChange: clearSelectedSession
            )
        }
    }

    /// Reading-type tag picker — pre-session ("flag this as
    /// 'sick' / 'late caffeine' before I start") so the
    /// selected tags persist onto the session when it is
    /// saved: `persistTagsAndNotes` for a quick reading (at
    /// stop) or one awaiting acceptance, `preSessionTagged`
    /// for an overnight or nap (at auto-accept). They are
    /// held in this view's state until then. Same gating
    /// as `RecordSelectedSessionHeader` above so tags only
    /// appear once the user has committed to a session
    /// type; hidden the moment recording starts so the
    /// live HRV view stays clean.
    @ViewBuilder
    var preSessionTagSection: some View {
        if selectedSessionType != nil, !isSessionActive {
            ReadingTagSelector(
                selectedTags: selectedTags,
                onToggle: { toggleTag($0) },
                onMore: { showingTagPicker = true }
            )
        }
    }

    func clearSelectedSession() {
        withAnimation { selectedSessionType = nil }
    }
}
