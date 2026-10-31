// Adapted from paseo/packages/cli/src/commands/agent/update.ts (parseLabelOptions)
// (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra).
import Foundation

/// Agent labels as the official CLI writes them: `key=value`, several separated by commas.
/// The key is trimmed and must not be empty; text without a separator is not a label.
/// Chinese input methods produce full-width punctuation, so `＝`, `，` and `、` count too.
public enum AgentLabels {
    public enum ParseError: Error, Equatable {
        case empty
        case missingValue(String)
        case reservedKey(String)
    }

    public static func parse(_ text: String) -> Result<[String: String], ParseError> {
        var labels: [String: String] = [:]
        for segment in text.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" }) {
            let label = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty { continue }
            guard let separator = label.firstIndex(where: { $0 == "=" || $0 == "＝" }) else {
                return .failure(.missingValue(label))
            }
            let key = label[..<separator].trimmingCharacters(in: .whitespaces)
            let value = label[label.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { return .failure(.missingValue(label)) }
            // paseo.* keys belong to the daemon (parent agent, open tabs).
            guard !key.hasPrefix("paseo.") else { return .failure(.reservedKey(key)) }
            labels[key] = value
        }
        return labels.isEmpty ? .failure(.empty) : .success(labels)
    }
}
