import SwiftUI

/// The notice shown each time Flo opens on Apple's on-device model: Apple
/// limits how many questions that model answers in a row while the phone is
/// locked or a workout is running, then pauses it (`AppleModelPause`). The
/// user dismisses it each time, or picks "Don't show again", which is kept.
enum AppleModelLimitNotice {
    /// Where "Don't show again" is kept.
    static let hiddenKey = "flo.appleModelLimitNotice.hidden"

    /// Whether the notice is due for Flo answering with `provider`.
    static func isDue(for provider: ProviderID, defaults: UserDefaults = .standard) -> Bool {
        provider == .apple && !defaults.bool(forKey: hiddenKey)
    }

    static var title: String {
        String(localized: "Apple limits Flo's on-device AI", bundle: LanguageManager.appBundle)
    }

    static var message: String {
        String(
            localized: """
            Flo is using Apple's on-device model. When your phone is locked or a workout is running, Apple limits how many \
            questions it answers in a row, then pauses it for a few minutes. Flo still answers from your own records, and tells \
            you when Apple's model is back. Keep the screen on, or add your own AI key in Settings → Flo, to avoid the limit.
            """,
            bundle: LanguageManager.appBundle
        )
    }
}

extension View {
    /// Presents `AppleModelLimitNotice` while `isPresented` is true;
    /// `onDismiss` runs after either button.
    func appleModelLimitNotice(isPresented: Binding<Bool>, onDismiss: @escaping () -> Void = {}) -> some View {
        alert(AppleModelLimitNotice.title, isPresented: isPresented) {
            Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { onDismiss() }
            Button(String(localized: "Don't show again", bundle: LanguageManager.appBundle)) {
                UserDefaults.standard.set(true, forKey: AppleModelLimitNotice.hiddenKey)
                onDismiss()
            }
        } message: {
            Text(AppleModelLimitNotice.message)
        }
    }
}
