import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Apple Intelligence `Tool` protocol adapter.
///
/// Wraps a `ToolSpec` and a handler into the `Tool` that
/// `LanguageModelSession(tools:)` takes, so Apple's model reaches the same
/// catalog the cloud providers call. Each tool's arguments are generated
/// against its own schema (`AppleToolSchema`), built from the spec's
/// parameters, so the handler always receives a JSON object of the tool's
/// parameters: the same JSON a cloud provider sends over the wire.
///
/// Wired behind `#if canImport(FoundationModels)` + `#available(iOS 26, *)`,
/// the same gate as `AppleFoundationProvider`. On older iOS the symbol
/// doesn't exist and the provider takes its toolless code path; an empty
/// tool array is toolless mode too.
#if canImport(FoundationModels)
    @available(iOS 26, *)
    struct AppleToolAdapter: Tool {
        /// The wrapped tool's name. Forwarded to Apple's `Tool` protocol.
        let name: String

        /// The wrapped tool's description (the prompt the model sees
        /// when deciding whether to call the tool).
        let description: String

        /// The tool's parameters as the schema guided generation holds a
        /// call to; the framework also puts it in the prompt
        /// (`includesSchemaInInstructions`).
        let parameters: GenerationSchema

        /// The handler that resolves the tool. Takes the call's arguments
        /// as a JSON object, returns a string the model reads back.
        /// Implementation lives in `AppleToolDispatcher`, which resolves
        /// through `CompactToolRouter`.
        let handler: @Sendable (String) async throws -> String

        /// Apple invokes this when the model calls the tool. `arguments`
        /// was generated against `parameters`, so its JSON is an object of
        /// them. `Output = String`: `String` is `PromptRepresentable`.
        func call(arguments: GeneratedContent) async throws -> String {
            try await handler(arguments.jsonString)
        }
    }
#endif

/// Turns the cross-provider `[ToolSpec]` catalog into what Apple's on-device
/// model takes. The token arithmetic here is plain Swift and compiles
/// everywhere; `wrap`, which builds the `Tool` itself, exists only where
/// FoundationModels does (iOS 26+), and without it the caller takes the
/// toolless code path.
enum AppleToolCatalog {
    /// Framing each tool adds beyond its words.
    private static let toolOverheadTokens = 10
    /// Framing each parameter adds beyond its words.
    private static let parameterOverheadTokens = 6

    /// Estimated tokens one tool adds to the session: its name and
    /// description, and each parameter's name, type and description, plus
    /// framing. Counted against Apple's window alongside the instructions;
    /// iOS 26.4 and later count it exactly
    /// (`AppleFoundationProvider.modelToolTokens`).
    static func estimatedTokens(for spec: ToolSpec) -> Int {
        let parameters = spec.inputSchema.properties.map { name, property in
            AppleContextCompactor.estimateTokens(name + property.type + property.description) + parameterOverheadTokens
        }
        return AppleContextCompactor.estimateTokens(spec.name + spec.description) + parameters.reduce(toolOverheadTokens, +)
    }
}

#if canImport(FoundationModels)
    extension AppleToolCatalog {
        /// `spec` as an Apple `Tool` whose handler gets the call's JSON
        /// arguments, the same JSON-string-in, string-out shape the cloud
        /// providers' tool calls resolve through. Nil, logged, when its
        /// parameters make no schema (`GenerationSchema.SchemaError`), which
        /// a spec's unique parameter names rule out; the tool is then left
        /// out of the session.
        @available(iOS 26, *)
        static func wrap(
            _ spec: ToolSpec,
            handler: @escaping @Sendable (String) async throws -> String
        ) -> (any Tool)? {
            do {
                let parameters = try AppleToolSchema.generationSchema(for: spec)
                return AppleToolAdapter(name: spec.name, description: spec.description, parameters: parameters, handler: handler)
            } catch {
                debugLog("[AppleTools] \(spec.name) left out: its parameters make no schema (\(error.localizedDescription))", level: .error)
                return nil
            }
        }
    }
#endif
