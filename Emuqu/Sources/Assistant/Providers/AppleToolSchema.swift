import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

#if canImport(FoundationModels)
    /// A `ToolSpec`'s parameters as the schema Apple's guided generation
    /// holds a tool call to: an object with each parameter by its name and
    /// type, the required ones always present. The model cannot send a bare
    /// value or a broken object, and a name the tool does not take is never
    /// generated. The spec's own description of each parameter goes with it.
    @available(iOS 26, *)
    enum AppleToolSchema {
        /// Throws `GenerationSchema.SchemaError` when the parameters make no
        /// valid schema.
        static func generationSchema(for spec: ToolSpec) throws -> GenerationSchema {
            let properties = spec.inputSchema.properties.sorted { $0.key < $1.key }.map { name, property in
                DynamicGenerationSchema.Property(
                    name: name, description: property.description,
                    schema: valueSchema(ofType: property.type), isOptional: !spec.inputSchema.required.contains(name)
                )
            }
            return try GenerationSchema(root: DynamicGenerationSchema(name: spec.name, properties: properties), dependencies: [])
        }

        /// The schema of one parameter's value, by its JSON Schema type.
        private static func valueSchema(ofType type: String) -> DynamicGenerationSchema {
            switch type {
            case "integer": DynamicGenerationSchema(type: Int.self)
            case "number": DynamicGenerationSchema(type: Double.self)
            case "boolean": DynamicGenerationSchema(type: Bool.self)
            default: DynamicGenerationSchema(type: String.self)
            }
        }
    }
#endif
