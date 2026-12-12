import Foundation

public struct CodexHookInstallerManifest: Equatable, Codable, Sendable {
    public static let fileName = "signal-light-install.json"

    public var hookCommand: String
    public var enabledCodexHooksFeature: Bool
    public var previouslyDisabled: Bool?
    public var installedAt: Date

    public init(
        hookCommand: String,
        enabledCodexHooksFeature: Bool,
        installedAt: Date = .now
    ) {
        self.hookCommand = hookCommand
        self.enabledCodexHooksFeature = enabledCodexHooksFeature
        self.installedAt = installedAt
    }
}

public struct CodexFeatureMutation: Equatable, Sendable {
    public var contents: String
    public var changed: Bool
    public var featureEnabledByInstaller: Bool

    public init(contents: String, changed: Bool, featureEnabledByInstaller: Bool) {
        self.contents = contents
        self.changed = changed
        self.featureEnabledByInstaller = featureEnabledByInstaller
    }
}

public struct CodexHookFileMutation: Equatable, Sendable {
    public var contents: Data?
    public var changed: Bool
    public var hasRemainingHooks: Bool

    public init(contents: Data?, changed: Bool, hasRemainingHooks: Bool) {
        self.contents = contents
        self.changed = changed
        self.hasRemainingHooks = hasRemainingHooks
    }
}

public enum CodexHooksFeatureFlagKey: String, Equatable, Sendable {
    case current = "hooks"
    case legacy = "codex_hooks"

    var alternate: CodexHooksFeatureFlagKey {
        switch self {
        case .current:
            return .legacy
        case .legacy:
            return .current
        }
    }
}

public enum CodexHookInstallerError: Error, LocalizedError {
    case invalidHooksJSON
    case invalidHookStructure

    public var errorDescription: String? {
        switch self {
        case .invalidHooksJSON:
            "The existing Codex hooks file is not valid JSON."
        case .invalidHookStructure:
            "The existing Codex hooks structure cannot be safely updated."
        }
    }
}

public enum CodexHookInstaller {
    public static let managedTimeout = 5
    private static let currentFeatureKey = CodexHooksFeatureFlagKey.current.rawValue
    private static let legacyFeatureKey = CodexHooksFeatureFlagKey.legacy.rawValue

    private static let eventSpecs: [(name: String, matcher: String?, timeout: Int?)] = [
        // `compact` fires mid-turn before Codex immediately continues. Treating
        // it as a new idle session would hide work until the turn ends.
        ("SessionStart", "startup|resume|clear|fork", managedTimeout),
        ("UserPromptSubmit", nil, managedTimeout),
        // A tool starting means an approval was resolved; publish work
        // immediately instead of waiting for the tool to finish.
        ("PreToolUse", nil, managedTimeout),
        ("PostToolUse", nil, managedTimeout),
        ("Stop", nil, managedTimeout),
        // Codex caps these at 3 seconds, including when configured explicitly.
        ("SessionEnd", nil, 3),
        ("Interrupt", nil, 3),
    ]

    /// The event names the managed install writes — exposed so the CLI can
    /// show exactly what "安装 hooks" hooked up.
    public static var managedEventNames: [String] {
        eventSpecs.map(\.name)
    }

    public static func hookCommand(for binaryPath: String) -> String {
        "\(shellQuote(binaryPath)) --source codex"
    }

    public static func installHooksJSON(
        existingData: Data?,
        hookCommand: String,
        previousHookCommand: String? = nil
    ) throws -> CodexHookFileMutation {
        var rootObject = try loadRootObject(from: existingData)
        if let hooks = rootObject["hooks"], !(hooks is [String: Any]) {
            throw CodexHookInstallerError.invalidHookStructure
        }
        let existingHooksObject = rootObject["hooks"] as? [String: Any] ?? [:]
        var hooksObject: [String: Any] = [:]

        // Remove only commands recorded by this installation, including a
        // hook left under an event no longer used by the current version.
        for (eventName, value) in existingHooksObject {
            guard let existingGroups = value as? [Any] else {
                hooksObject[eventName] = value
                continue
            }
            let cleanedGroups = HookGroups.removingCommands(
                from: existingGroups,
                current: hookCommand,
                previous: previousHookCommand
            )
            if !cleanedGroups.isEmpty || existingGroups.isEmpty {
                hooksObject[eventName] = cleanedGroups
            }
        }

        for spec in eventSpecs {
            if let existingGroups = existingHooksObject[spec.name], !(existingGroups is [Any]) {
                throw CodexHookInstallerError.invalidHookStructure
            }
            let existingGroups = hooksObject[spec.name] as? [Any] ?? []
            hooksObject[spec.name] = existingGroups + [
                managedGroup(matcher: spec.matcher, hookCommand: hookCommand, timeout: spec.timeout)
            ]
        }

        rootObject["hooks"] = hooksObject
        let data = try serialize(rootObject)
        let changed = data != existingData
        return CodexHookFileMutation(contents: data, changed: changed, hasRemainingHooks: true)
    }

    public static func uninstallHooksJSON(
        existingData: Data?,
        managedCommand: String?
    ) throws -> CodexHookFileMutation {
        guard let existingData else {
            return CodexHookFileMutation(contents: nil, changed: false, hasRemainingHooks: false)
        }

        var rootObject = try loadRootObject(from: existingData)
        guard let rawHooks = rootObject["hooks"] else {
            return CodexHookFileMutation(contents: existingData, changed: false, hasRemainingHooks: true)
        }
        guard var hooksObject = rawHooks as? [String: Any] else {
            return CodexHookFileMutation(contents: existingData, changed: false, hasRemainingHooks: true)
        }
        var mutated = false

        // Scan every event in the file, not just the ones this installer
        // currently writes: installs from older versions may have left
        // managed hooks under events the minimal set no longer uses.
        for eventName in Array(hooksObject.keys) {
            guard let existingGroups = hooksObject[eventName] as? [Any] else { continue }
            guard HookGroups.containsCommand(managedCommand, in: existingGroups) else { continue }
            mutated = true
            let cleanedGroups = HookGroups.removingCommands(from: existingGroups, current: managedCommand)
            if cleanedGroups.isEmpty {
                hooksObject.removeValue(forKey: eventName)
            } else {
                hooksObject[eventName] = cleanedGroups
            }
        }

        // Nothing of ours here: return the original bytes untouched so a
        // caller can never rewrite (or reformat) another tool's hooks.json.
        // `hasRemainingHooks` stays `true` — with no managed hook found, this
        // run must not touch the shared feature flag either (only a run that
        // actually removed hooks knows the flag has become unnecessary).
        guard mutated else {
            return CodexHookFileMutation(contents: existingData, changed: false, hasRemainingHooks: true)
        }

        if hooksObject.isEmpty {
            rootObject.removeValue(forKey: "hooks")
            let contents = rootObject.isEmpty ? nil : try serialize(rootObject)
            return CodexHookFileMutation(contents: contents, changed: true, hasRemainingHooks: false)
        }

        rootObject["hooks"] = hooksObject
        let data = try serialize(rootObject)
        return CodexHookFileMutation(contents: data, changed: true, hasRemainingHooks: true)
    }

    /// Enables the current Codex hooks feature flag and migrates the legacy flag when present.
    public static func enableCodexHooksFeature(
        in contents: String,
        preferredKey: CodexHooksFeatureFlagKey = .current
    ) -> CodexFeatureMutation {
        var lines = contents.components(separatedBy: "\n")
        let featureKey = preferredKey.rawValue
        let alternateFeatureKey = preferredKey.alternate.rawValue

        if let hooksIndex = lineIndex(ofKey: featureKey, inSection: "features", lines: lines) {
            let alternateWasEnabled = featureValue(for: alternateFeatureKey, lines: lines) == true
            if featureValue(for: featureKey, lines: lines) == true {
                removeFeatureLine(alternateFeatureKey, from: &lines)
                let updatedContents = lines.joined(separator: "\n")
                return CodexFeatureMutation(
                    contents: updatedContents,
                    changed: updatedContents != contents,
                    featureEnabledByInstaller: false
                )
            }

            lines[hooksIndex] = setFeatureValue(true, in: lines[hooksIndex])
            removeFeatureLine(alternateFeatureKey, from: &lines)
            return CodexFeatureMutation(
                contents: lines.joined(separator: "\n"),
                changed: true,
                featureEnabledByInstaller: !alternateWasEnabled
            )
        }

        if let legacyHookIndex = lineIndex(ofKey: alternateFeatureKey, inSection: "features", lines: lines) {
            let legacyWasEnabled = featureValue(for: alternateFeatureKey, lines: lines) == true
            lines[legacyHookIndex] = "\(featureKey) = true"
            return CodexFeatureMutation(
                contents: lines.joined(separator: "\n"),
                changed: true,
                featureEnabledByInstaller: !legacyWasEnabled
            )
        }

        if let featuresRange = sectionRange(named: "features", lines: lines) {
            let insertIndex = featuresRange.upperBound
            lines.insert("\(featureKey) = true", at: insertIndex)
            return CodexFeatureMutation(
                contents: lines.joined(separator: "\n"),
                changed: true,
                featureEnabledByInstaller: true
            )
        }

        if !lines.isEmpty, lines.last?.isEmpty == false {
            lines.append("")
        }
        lines.append("[features]")
        lines.append("\(featureKey) = true")

        return CodexFeatureMutation(
            contents: lines.joined(separator: "\n"),
            changed: true,
            featureEnabledByInstaller: true
        )
    }

    private static func setFeatureValue(_ enabled: Bool, in line: String) -> String {
        var updated = line
        if let range = updated.range(of: enabled ? "false" : "true") {
            updated.replaceSubrange(range, with: String(enabled))
        }
        return updated
    }

    static func hasDisabledFeature(in contents: String) -> Bool {
        let lines = contents.components(separatedBy: "\n")
        return [currentFeatureKey, legacyFeatureKey].contains { featureValue(for: $0, lines: lines) == false }
    }

    /// Removes hook feature flags that were previously enabled by the managed installer.
    public static func disableCodexHooksFeatureIfManaged(
        in contents: String,
        restoreDisabled: Bool = false
    ) -> CodexFeatureMutation {
        var lines = contents.components(separatedBy: "\n")
        guard !lines.contains(where: { line in
            let header = line.trimmingCharacters(in: .whitespaces)
            return header.hasPrefix("[hooks") || header.hasPrefix("[[hooks") || header.hasPrefix("hooks.")
        }), let featuresRange = sectionRange(named: "features", lines: lines) else {
            return CodexFeatureMutation(contents: contents, changed: false, featureEnabledByInstaller: false)
        }

        var removedFeatureFlag = false
        for key in [currentFeatureKey, legacyFeatureKey] {
            if featureValue(for: key, lines: lines) == true,
               let index = lineIndex(ofKey: key, inSection: "features", lines: lines) {
                if restoreDisabled {
                    lines[index] = setFeatureValue(false, in: lines[index])
                } else {
                    lines.remove(at: index)
                }
                removedFeatureFlag = true
            }
        }
        guard removedFeatureFlag else {
            return CodexFeatureMutation(contents: contents, changed: false, featureEnabledByInstaller: false)
        }

        let updatedRange = sectionRange(named: "features", lines: lines) ?? featuresRange
        let remainingFeatureLines = lines[updatedRange.lowerBound + 1..<updatedRange.upperBound]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        let featuresHeaderIndex = updatedRange.lowerBound
        if remainingFeatureLines.isEmpty, lines[featuresHeaderIndex] == "[features]" {
            lines.remove(at: featuresHeaderIndex)
            if featuresHeaderIndex < lines.count, lines[featuresHeaderIndex].isEmpty {
                lines.remove(at: featuresHeaderIndex)
            }
        }

        return CodexFeatureMutation(
            contents: lines.joined(separator: "\n"),
            changed: true,
            featureEnabledByInstaller: false
        )
    }

    /// Returns whether the config enables Codex hooks using either the current or legacy flag.
    public static func isCodexHooksFeatureEnabled(in contents: String) -> Bool {
        let lines = contents.components(separatedBy: "\n")
        return featureValue(for: currentFeatureKey, lines: lines) == true
            || featureValue(for: legacyFeatureKey, lines: lines) == true
    }

    /// Detects the Codex hook feature flag supported by the installed CLI.
    public static func preferredCodexHooksFeatureKey() -> CodexHooksFeatureFlagKey {
        if let featureKey = commandOutput(arguments: ["features", "list"])
            .flatMap(preferredCodexHooksFeatureKey(fromFeatureList:)) {
            return featureKey
        }

        if let featureKey = commandOutput(arguments: ["--version"])
            .flatMap(preferredCodexHooksFeatureKey(fromVersionOutput:)) {
            return featureKey
        }

        return .current
    }

    private static func loadRootObject(from data: Data?) throws -> [String: Any] {
        guard let data else {
            return [:]
        }

        // Any parse failure — not just a valid-JSON non-object root — is this
        // product's "your config isn't usable" case, and must surface as that
        // typed error rather than as `JSONSerialization`'s Cocoa error, which
        // the caller would otherwise show verbatim.
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let rootObject = object as? [String: Any] else {
            throw CodexHookInstallerError.invalidHooksJSON
        }

        return rootObject
    }

    private static func serialize(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    static func installedEvents(in data: Data?, command: String) throws -> [String] {
        let root = try loadRootObject(from: data)
        let hooks = root["hooks"] as? [String: Any] ?? [:]
        return HookGroups.installedEvents(in: hooks, command: command, orderedBy: managedEventNames)
    }

    private static func managedGroup(matcher: String?, hookCommand: String, timeout: Int?) -> [String: Any] {
        var hookEntry: [String: Any] = [
            "type": "command",
            "command": hookCommand,
        ]
        if let timeout {
            hookEntry["timeout"] = timeout
        }

        var group: [String: Any] = ["hooks": [hookEntry]]

        if let matcher {
            group["matcher"] = matcher
        }

        return group
    }

    private static func sectionRange(named section: String, lines: [String]) -> Range<Int>? {
        guard let headerIndex = lines.firstIndex(where: { line in
            let header = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespacesAndNewlines)
            return header == "[\(section)]"
        }) else {
            return nil
        }

        var endIndex = lines.count
        for index in (headerIndex + 1)..<lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.contains("]") {
                endIndex = index
                break
            }
        }

        return headerIndex..<endIndex
    }

    private static func lineIndex(ofKey key: String, inSection section: String, lines: [String]) -> Int? {
        guard let range = sectionRange(named: section, lines: lines) else {
            return nil
        }

        for index in (range.lowerBound + 1)..<range.upperBound {
            if featureAssignment(in: lines[index])?.key == key {
                return index
            }
        }

        return nil
    }

    /// Removes a feature flag line from the `[features]` section if it exists.
    private static func removeFeatureLine(_ key: String, from lines: inout [String]) {
        if let index = lineIndex(ofKey: key, inSection: "features", lines: lines) {
            lines.remove(at: index)
        }
    }

    /// Reads a boolean value from a feature flag line in the `[features]` section.
    private static func featureValue(for key: String, lines: [String]) -> Bool? {
        guard let index = lineIndex(ofKey: key, inSection: "features", lines: lines) else {
            return nil
        }

        guard let assignment = featureAssignment(in: lines[index]) else {
            return nil
        }

        switch assignment.value.lowercased() {
        case "true":
            return true
        case "false":
            return false
        default:
            return nil
        }
    }

    /// Parses a simple TOML-style key/value assignment and ignores trailing comments.
    private static func featureAssignment(in line: String) -> (key: String, value: String)? {
        let uncommented = line
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? line
        let parts = uncommented.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2, !parts[0].isEmpty else {
            return nil
        }

        return (key: parts[0], value: parts[1])
    }

    /// Parses `codex features list` output to find the supported hook feature flag.
    static func preferredCodexHooksFeatureKey(fromFeatureList output: String) -> CodexHooksFeatureFlagKey? {
        let featureNames = Set(output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            line.split(whereSeparator: \.isWhitespace).first.map(String.init)
        })

        if featureNames.contains(currentFeatureKey) {
            return .current
        }
        if featureNames.contains(legacyFeatureKey) {
            return .legacy
        }
        return nil
    }

    /// Infers the hook feature flag from `codex --version` when feature listing is unavailable.
    static func preferredCodexHooksFeatureKey(fromVersionOutput output: String) -> CodexHooksFeatureFlagKey? {
        guard let versionToken = output.split(whereSeparator: \.isWhitespace).first(where: { token in
            token.first?.isNumber == true
        }) else {
            return nil
        }

        let components = versionToken.split(separator: ".").compactMap { Int($0) }
        guard components.count >= 2 else {
            return nil
        }

        let major = components[0]
        let minor = components[1]
        return major > 0 || minor >= 130 ? .current : .legacy
    }

    private static func commandOutput(arguments: [String]) -> String? {
        for command in codexCommandCandidates() {
            if let output = runCommand(
                executableURL: command.executableURL,
                arguments: command.prefixArguments + arguments
            ) {
                return output
            }
        }

        return nil
    }

    /// Returns Codex CLI locations to probe, including app-bundled and shell-installed builds.
    private static func codexCommandCandidates() -> [(executableURL: URL, prefixArguments: [String])] {
        var candidates: [(executableURL: URL, prefixArguments: [String])] = [
            (URL(fileURLWithPath: "/usr/bin/env"), ["codex"]),
        ]

        for path in [
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
        ] {
            if FileManager.default.isExecutableFile(atPath: path) {
                candidates.append((URL(fileURLWithPath: path), []))
            }
        }

        return candidates
    }

    private static func runCommand(executableURL: URL, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    private static func shellQuote(_ string: String) -> String {
        guard !string.isEmpty else {
            return "''"
        }

        return "'\(string.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
