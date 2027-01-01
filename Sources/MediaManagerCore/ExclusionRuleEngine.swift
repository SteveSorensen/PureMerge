import Foundation

public struct ExclusionRuleEngine: Sendable {
    public init() {}

    /// Returns the first enabled matching rule pattern if the relative path should be excluded.
    public func matchingPattern(
        relativePath: String,
        isDirectory: Bool,
        rules: [ExclusionRule]
    ) -> String? {
        let components = relativePath.split(separator: "/").map(String.init)
        let fileName = components.last ?? relativePath

        for rule in rules where rule.isEnabled {
            let rawTokens = rule.pattern
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for token in rawTokens {
                if token.hasSuffix("/") {
                    let dirName = String(token.dropLast())
                    if components.contains(where: { globMatch(pattern: dirName, text: $0) }) {
                        return rule.pattern
                    }
                    if isDirectory && globMatch(pattern: dirName, text: fileName) {
                        return rule.pattern
                    }
                } else {
                    if globMatch(pattern: token, text: fileName) || globMatch(pattern: token, text: relativePath) {
                        return rule.pattern
                    }
                }
            }
        }
        return nil
    }

    /// Fast glob matching supporting `*` and `?` (case-insensitive on macOS).
    public func globMatch(pattern: String, text: String) -> Bool {
        let lp = pattern.lowercased()
        let lt = text.lowercased()

        // Fast paths avoid allocating DP tables for 99% of common rules
        if !lp.contains("*") && !lp.contains("?") {
            return lp == lt
        }
        if lp.hasPrefix("*") && !lp.dropFirst().contains("*") && !lp.contains("?") {
            return lt.hasSuffix(lp.dropFirst())
        }
        if lp.hasSuffix("*") && !lp.dropLast().contains("*") && !lp.contains("?") {
            return lt.hasPrefix(lp.dropLast())
        }

        let p = Array(lp)
        let t = Array(lt)
        var dp = Array(repeating: Array(repeating: false, count: t.count + 1), count: p.count + 1)
        dp[0][0] = true

        for i in 1...p.count {
            if p[i - 1] == "*" {
                dp[i][0] = dp[i - 1][0]
            }
        }

        if p.isEmpty || t.isEmpty {
            return dp[p.count][t.count]
        }

        for i in 1...p.count {
            for j in 1...t.count {
                if p[i - 1] == "*" {
                    dp[i][j] = dp[i - 1][j] || dp[i][j - 1]
                } else if p[i - 1] == "?" || p[i - 1] == t[j - 1] {
                    dp[i][j] = dp[i - 1][j - 1]
                }
            }
        }
        return dp[p.count][t.count]
    }
}
