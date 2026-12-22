// The container's AI-provider group: keys, routing and their telemetry.
// Part of the composition root.

import Foundation
import os
import SwiftUI

/// AI providers, keys, routing and their telemetry.
struct ProviderServices: Sendable {
    let overrides: AppDependencies.Overrides

    var apiKeyStore: APIKeyStore {
        if let substitute = overrides.apiKeyStore { return substitute }
        return APIKeyStore.shared
    }
    @MainActor
    var appleToolDispatcher: AppleToolDispatcher {
        if let substitute = overrides.appleToolDispatcher { return substitute }
        return AppleToolDispatcher.shared
    }
    @MainActor
    var capabilityClassifier: CapabilityClassifier {
        if let substitute = overrides.capabilityClassifier { return substitute }
        return CapabilityClassifier.shared
    }
    @MainActor
    var llmCacheTelemetry: LLMCacheTelemetry {
        if let substitute = overrides.llmCacheTelemetry { return substitute }
        return LLMCacheTelemetry.shared
    }
    @MainActor
    var llmRequestAudit: LLMRequestAudit {
        if let substitute = overrides.llmRequestAudit { return substitute }
        return LLMRequestAudit.shared
    }
    @MainActor
    var providerConsentTracker: ProviderConsentTracker {
        if let substitute = overrides.providerConsentTracker { return substitute }
        return ProviderConsentTracker.shared
    }
    @MainActor
    var providerRegistry: ProviderRegistry {
        if let substitute = overrides.providerRegistry { return substitute }
        return ProviderRegistry.shared
    }
    /// Where Apple Intelligence stands on this iPhone, as the system reports it.
    var appleIntelligenceStatus: AppleIntelligenceStatus {
        overrides.appleIntelligenceStatus ?? .current
    }
    @MainActor
    var smartProviderRouter: SmartProviderRouter {
        if let substitute = overrides.smartProviderRouter { return substitute }
        return SmartProviderRouter.shared
    }
    @MainActor
    var webSearchService: WebSearchService {
        if let substitute = overrides.webSearchService { return substitute }
        return WebSearchService.shared
    }
    @MainActor
    var whisperKitSTTBridge: WhisperKitSTTBridge {
        if let substitute = overrides.whisperKitSTTBridge { return substitute }
        return WhisperKitSTTBridge.shared
    }
}
