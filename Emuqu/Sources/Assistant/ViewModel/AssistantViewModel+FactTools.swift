// The fact registries and tool schema a send uses, cached until the archive
// changes or the user refreshes the data context, and the catalog-hash check.

import Combine
import Foundation
import os.log
import SwiftUI

@MainActor
extension AssistantViewModel {
    /// The registry whose namespaces read only what a provider with
    /// `sharing` may be given (`FactServices`).
    func factRegistry(for sharing: HealthDataSharing) -> FactResolverRegistry {
        if let registry = cachedFactRegistries[sharing] { return registry }
        let registry = AppFactResolverFactory.build(
            archive: services.sessionArchive,
            settings: { [services] in services.settingsManager.settingsSnapshot },
            services: services.facts(sharing: sharing)
        )
        cachedFactRegistries[sharing] = registry
        return registry
    }

    /// The tool schema every provider is offered. CompactToolRouter exposes
    /// 24 read tools + up to 23 action tools instead of one tool per
    /// fact-catalog entry (~212): the model picks fewer, well-described
    /// tools, and the underlying resolvers stay granular. The schema is the
    /// same for every sharing; it is read from the whole-data registry.
    func factTools() -> [ToolSpec] {
        if let tools = cachedFactTools { return tools }
        let tools = CompactToolRouter.schema(registry: factRegistry(for: .allData))
        cachedFactTools = tools
        return tools
    }

    /// Drops the cached registries so the next dispatch rebuilds. Called by
    /// the "Refresh data context" menu action (`invalidateContext()`) and
    /// whenever the session archive changes.
    func invalidateFactRegistry() {
        cachedFactRegistries = [:]
        cachedFactTools = nil
    }

    /// Cap `tools` at a provider's schema limit (`maxToolSchemaCount`) by
    /// keeping the first `cap` entries, in `ToolRetriever`'s order (ranked by
    /// relevance once the schema outgrows the retriever's target). When `cap`
    /// is nil or `tools.count <= cap`, returns the input unchanged — the
    /// compact schema (24 read tools plus up to 23 action tools) is under
    /// every provider's cap.
    static func trimTools(_ tools: [ToolSpec], to cap: Int?) -> [ToolSpec] {
        guard let cap, tools.count > cap, cap > 0 else { return tools }
        return Array(tools.prefix(cap))
    }

    /// Byte-identity check on the cacheable prefix, in every build (not
    /// only Debug); drift is logged as a warning. When the
    /// schema hash changes turn-to-turn, it means SOMETHING in the tool
    /// catalog shifted — usually benign (availability range crossed a
    /// month boundary, a new session was recorded bumping hasData for an
    /// entry), but occasionally a real bug (non-deterministic encoding,
    /// stale metadata source, a per-request field leaking in). Every
    /// drift event is logged with both hashes so we can correlate with
    /// cache-hit telemetry dips.
    func checkCatalogHashStability(newHash: String) async {
        defer { lastCatalogHash = newHash }
        guard let previous = lastCatalogHash else {
            debugLog("[Assistant] catalog hash initialised: \(String(newHash.prefix(12)))")
            return
        }
        guard previous != newHash else { return }
        debugLog("[Assistant] catalog hash changed \(String(previous.prefix(12))) → \(String(newHash.prefix(12))) — cache invalidation expected this turn", level: .warning)
    }

    /// The "Refresh data context" menu action. The context itself is rebuilt
    /// on every send; this wipes the per-session summary cache and the
    /// cached fact registry, then builds a context in the background so the
    /// summaries are regenerated before the user's next question.
    func invalidateContext() {
        services.analysisSummaryCache.clear()
        // Also drop the cached fact registry so the next
        // send rebuilds it fresh. The "Refresh data context" menu entry
        // is the user's gesture for "I want the AI to see the new data";
        // a stale registry would defeat that.
        invalidateFactRegistry()
        let source = contextSource
        Task.detached(priority: .utility) {
            await source.warmContext()
        }
    }
}
