@testable import Emuqu
import Foundation

// Test-only constructors for the fact layer at `.allData`: the whole data
// every existing fact test reads. Production code cannot see these and has
// to state the sharing of the provider it answers.

extension FactServices {
    init(_ container: AppDependencies) {
        self.init(container, sharing: .allData)
    }
}

extension FactResolverRegistry {
    convenience init(now: @escaping @Sendable () -> Date) {
        self.init(sharing: .allData, now: now)
    }
}

extension TurnFactRegistries {
    /// Turn registries that answer every provider with `registry`.
    static func serving(_ registry: FactResolverRegistry) -> TurnFactRegistries {
        TurnFactRegistries { _ in registry }
    }
}
