// The container's assistant group: chat, voice, context and the live brokers.
// Part of the composition root.

import Foundation
import os
import SwiftUI

/// The assistant: chat, memory, voice, inbox.
struct AssistantServices: Sendable {
    let overrides: AppDependencies.Overrides

    var analysisSummaryCache: AnalysisSummaryCache {
        if let substitute = overrides.analysisSummaryCache { return substitute }
        return AnalysisSummaryCache.shared
    }
    @MainActor
    var assistantArtifactStore: AssistantArtifactStore {
        if let substitute = overrides.assistantArtifactStore { return substitute }
        return AssistantArtifactStore.shared
    }
    /// The app's source on the live container; any other builds one over itself,
    /// so the archive, settings and brokers it reads are this container's. The
    /// source keeps no state, so a second one duplicates nothing.
    var assistantContextSource: AssistantContextSource {
        if let substitute = overrides.assistantContextSource { return substitute }
        guard overrides !== AppDependencies.live.overrides else { return AssistantContextSource.shared }
        let container = AppDependencies(sharing: overrides)
        return overrides.derivedAssistantContextSource { AssistantContextSource(services: ContextServices(container)) }
    }
    @MainActor
    var assistantEmailBridge: AssistantEmailBridge {
        if let substitute = overrides.assistantEmailBridge { return substitute }
        return AssistantEmailBridge.shared
    }
    @MainActor
    var assistantInbox: AssistantInbox {
        if let substitute = overrides.assistantInbox { return substitute }
        return AssistantInbox.shared
    }
    @MainActor
    var assistantViewModel: AssistantViewModel {
        if let substitute = overrides.assistantViewModel { return substitute }
        return AssistantViewModel.shared
    }
    var conversationStore: ConversationStore {
        if let substitute = overrides.conversationStore { return substitute }
        return ConversationStore.shared
    }
    var liveHRVBroker: LiveHRVBroker {
        if let substitute = overrides.liveHRVBroker { return substitute }
        return LiveHRVBroker.shared
    }
    var liveWorkoutBroker: LiveWorkoutBroker {
        if let substitute = overrides.liveWorkoutBroker { return substitute }
        return LiveWorkoutBroker.shared
    }
    var userFactsStore: UserFactsStore {
        if let substitute = overrides.userFactsStore { return substitute }
        return UserFactsStore.shared
    }
    @MainActor
    var voiceConversationController: VoiceConversationController {
        if let substitute = overrides.voiceConversationController { return substitute }
        return VoiceConversationController.shared
    }
}
