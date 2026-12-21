import Foundation

/// The fact registries one turn resolves tool calls through: one per
/// `HealthDataSharing`, each built (or taken from the view model's cache) the
/// first time a round on a provider with that sharing asks, and started for
/// this turn then (`FactResolverRegistry.beginTurn`). Every round's tool calls
/// go to the registry for that round's own provider, whether it is the
/// primary, a fallback or a web-search escalation; there is no default.
@MainActor
final class TurnFactRegistries {
    private let source: (HealthDataSharing) -> FactResolverRegistry
    private var begun: [HealthDataSharing: FactResolverRegistry] = [:]

    /// `source` hands back the registry for a sharing.
    init(source: @escaping (HealthDataSharing) -> FactResolverRegistry) {
        self.source = source
    }

    /// The registry whose answers `provider` may be given.
    func registry(for provider: ProviderID) -> FactResolverRegistry {
        registry(sharing: .forProvider(provider))
    }

    /// The whole-data registry, which the tool schema, its catalog hash and
    /// tool retrieval read; it answers no provider's call by itself.
    var wholeDataRegistry: FactResolverRegistry {
        registry(sharing: .allData)
    }

    private func registry(sharing: HealthDataSharing) -> FactResolverRegistry {
        if let registry = begun[sharing] { return registry }
        let registry = source(sharing)
        registry.beginTurn()
        begun[sharing] = registry
        return registry
    }
}
