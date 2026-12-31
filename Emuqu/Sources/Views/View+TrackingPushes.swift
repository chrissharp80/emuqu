// Marks a tab as having a screen pushed over its top screen, which
// `MainTabView.returnToTop` reads.

import SwiftUI

extension View {
    /// Applied to a tab's top screen: it disappearing while its tab is the
    /// selected one means a screen was pushed over it; it appearing again
    /// means the tab is back on top.
    func trackingPushes(on tab: MainTabView.Tab, selected: MainTabView.Tab, pushed: Binding<Set<MainTabView.Tab>>) -> some View {
        onAppear { pushed.wrappedValue.remove(tab) }
            .onDisappear { if selected == tab { pushed.wrappedValue.insert(tab) } }
    }
}
