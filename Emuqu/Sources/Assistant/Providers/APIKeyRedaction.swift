// Scrubbing anything that looks like an API key out of text before it is logged
// or shown.

import Foundation

/// Remove anything that looks like an API key from an arbitrary string
/// (usually an HTTP response body we're about to log / surface). Providers
/// occasionally echo part of the request back in an error body; if that
/// string ever includes an `Authorization:` header or a raw key prefix,
/// this scrub keeps it out of logs + UI. The redaction is intentionally
/// conservative — broad regex, fail-safe.
func redactAPIKeys(_ text: String) -> String {
    var scrubbed = text
    let patterns = [
        #"sk-ant-[A-Za-z0-9_-]{20,}"#,   // Anthropic
        #"sk-(?:proj-)?[A-Za-z0-9_-]{20,}"#,  // OpenAI (incl. project keys)
        #"AIza[A-Za-z0-9_-]{20,}"#,      // Google / Gemini
        #"xai-[A-Za-z0-9_-]{20,}"#,      // xAI (Grok)
        #"tvly-[A-Za-z0-9_-]{16,}"#,     // Tavily (web search), "tvly-dev-…" included
        #"Bearer\s+[A-Za-z0-9._-]{20,}"#,
        #"(?i)authorization:\s*[^\s\"']+"#,
        #"(?i)x-api-key:\s*[^\s\"']+"#,
        #"(?i)x-goog-api-key:\s*[^\s\"']+"#
    ]
    for pattern in patterns {
        scrubbed = scrubbed.replacingOccurrences(
            of: pattern, with: "[redacted]", options: .regularExpression
        )
    }
    return scrubbed
}
