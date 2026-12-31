import SwiftUI

/// The Reports screen opened from another screen on one report
/// (`ReportRequest`): the Morning report, the Dashboard's report menu, the
/// workout summary and Flo all present this, in its own navigation stack
/// with a Done button.
struct ReportsSheet: View {
    let request: ReportRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ReportsListView(request: request)
                .toolbar { doneItem }
        }
    }

    private var doneItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }
}
