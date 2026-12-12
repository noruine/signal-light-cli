enum HookGroups {
    static func removingCommands(from groups: [Any], current: String?, previous: String? = nil) -> [Any] {
        groups.compactMap { item -> Any? in
            guard var group = item as? [String: Any], let hooks = group["hooks"] as? [Any] else {
                return item
            }
            let remaining = hooks.filter { hook in
                guard let command = (hook as? [String: Any])?["command"] as? String else { return true }
                return command != current && command != previous
            }
            guard remaining.count != hooks.count else { return item }
            guard !remaining.isEmpty else { return nil }
            group["hooks"] = remaining
            return group
        }
    }

    static func containsCommand(_ command: String?, in groups: [Any]) -> Bool {
        guard let command else { return false }
        return groups.contains { item in
            guard let hooks = (item as? [String: Any])?["hooks"] as? [Any] else { return false }
            return hooks.contains { ($0 as? [String: Any])?["command"] as? String == command }
        }
    }

    static func installedEvents(in hooks: [String: Any], command: String, orderedBy events: [String]) -> [String] {
        let names = hooks.keys.filter { name in
            containsCommand(command, in: hooks[name] as? [Any] ?? [])
        }
        return events.filter(names.contains) + names.filter { !events.contains($0) }.sorted()
    }
}
