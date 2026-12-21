// Following the conversation: auto-scroll while a reply streams, the pinned
// state, and the jump-to-latest button.

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    func withAutoScroll(_ content: some View, proxy: ScrollViewProxy) -> some View {
        content
            .onChange(of: viewModel.turns.last?.text) { _, _ in scrollForStreamedToken(proxy) }
            // A new turn arrived — animate to it even if the user had scrolled up.
            .onChange(of: viewModel.turns.count) { _, _ in jumpToBottom(proxy) }
            // User re-tapped the Assistant tab — jump to the latest message.
            .onChange(of: scrollToBottomSignal) { _, _ in jumpToBottom(proxy) }
            .onChange(of: voice.state) { _, _ in scrollForVoiceState(proxy) }
            .onChange(of: chatViewportHeight) { _, _ in scrollForViewportResize(proxy) }
            .onChange(of: viewModel.isStreaming) { _, streaming in if !streaming { scrollAfterStreamEnds(proxy) } }
            .task {
                // First time this view appears (or returns after being discarded)
                // — land at the bottom so the user sees the latest exchange.
                // .task runs after layout, so the proxy is ready to scroll.
                proxy.scrollTo("bottom", anchor: .bottom)
                isPinnedToBottom = true
            }
    }

    /// `frame` is the LazyVStack content's frame in the
    /// chatScroll coordinate space. When at the bottom of a
    /// scrolled-tall content view, `frame.maxY` equals the
    /// viewport height (so distance is 0). When scrolled UP to
    /// read history, `frame.maxY > viewportHeight` (the bottom
    /// of content sits below the visible area), so the gap to
    /// the bottom is `frame.maxY - viewportHeight`. Reversing
    /// the sign makes `isPinnedToBottom` always true once content
    /// exceeds the viewport — every streamed token then yanks the
    /// user back to the bottom even when they are reading earlier
    /// turns.
    func updatePinnedState(contentFrame frame: CGRect) {
        let distanceFromBottom = frame.maxY - chatViewportHeight
        if distanceFromBottom.isNaN {
            isPinnedToBottom = true
        } else {
            isPinnedToBottom = distanceFromBottom <= 150
        }
    }

    /// Streaming-token updates: scroll WITHOUT animation, and only
    /// if the user is currently pinned to the bottom. Animations
    /// per-token make streaming feel sluggish.
    private func scrollForStreamedToken(_ proxy: ScrollViewProxy) {
        guard isPinnedToBottom else { return }
        // Throttle to 250ms. Per-token scrollTo
        // fires layout passes faster than the user's
        // finger can compete, making it impossible to
        // scroll up to read history during a long response.
        let now = Date()
        guard now.timeIntervalSince(lastStreamingScrollAt) >= 0.25 else { return }
        lastStreamingScrollAt = now
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    /// The stream's last text update can land inside the 250 ms throttle and
    /// be skipped; when the stream ends, catch the tail up (still only while
    /// pinned to the bottom).
    private func scrollAfterStreamEnds(_ proxy: ScrollViewProxy) {
        guard isPinnedToBottom else { return }
        lastStreamingScrollAt = Date()
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    /// Animate to the newest message. After snapping to a new turn the user
    /// IS at the bottom, so re-pin.
    private func jumpToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
        isPinnedToBottom = true
    }

    /// When the voice status pill appears or
    /// disappears, the messages area shrinks/grows. Without a
    /// re-scroll, the latest content gets clipped behind the
    /// pill, cut off mid-sentence. Re-scroll to bottom whenever voice
    /// state changes so the latest content stays visible.
    private func scrollForVoiceState(_ proxy: ScrollViewProxy) {
        guard isPinnedToBottom else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// Also re-pin when the viewport itself resizes (keyboard
    /// show/hide, voice pill toggle, anything that changes the
    /// message area's height). Without this, content scrolled
    /// off the bottom stays hidden when the viewport grows.
    private func scrollForViewportResize(_ proxy: ScrollViewProxy) {
        guard isPinnedToBottom else { return }
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    /// Floating "scroll to latest" button. Shows
    /// only when the user has scrolled UP from the bottom.
    /// If streaming-token scrolls fight the user's, they can be left
    /// stuck above the latest content. Tapping this guarantees a jump
    /// to the bottom regardless of layout state.
    @ViewBuilder
    func scrollToLatestButton(_ proxy: ScrollViewProxy) -> some View {
        if !isPinnedToBottom {
            Button {
                jumpToBottom(proxy)
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white, Color.accentColor)
                    .background(Circle().fill(Color(.systemBackground)))
                    .shadow(radius: 4)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .padding(.trailing, 16)
            .padding(.bottom, 12)
            .accessibilityLabel(String(localized: "Scroll to latest message", bundle: LanguageManager.appBundle))
            .transition(.scale.combined(with: .opacity))
        }
    }
}
