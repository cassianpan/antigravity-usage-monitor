import Foundation

/// Lightweight, privacy-safe descriptor for a live `agy` CLI process detected by `ProcessMonitor`.
/// Carries only process identity, caller/host label, working-directory basename, and runner mode —
/// never prompt text, environment secrets, or full filesystem paths beyond isolated data roots.
public struct ActiveCLIRunnerDescriptor: Sendable, Equatable {
    public let pid: Int32
    public let isolatedDataRoot: String?
    public let callerLabel: String?
    public let workingDirectory: String?
    public let conversationId: String?
    public let isHeadlessRunner: Bool
    public let startedAt: Date?

    public init(
        pid: Int32,
        isolatedDataRoot: String? = nil,
        callerLabel: String? = nil,
        workingDirectory: String? = nil,
        conversationId: String? = nil,
        isHeadlessRunner: Bool = false,
        startedAt: Date? = nil
    ) {
        self.pid = pid
        self.isolatedDataRoot = isolatedDataRoot
        self.callerLabel = callerLabel
        self.workingDirectory = workingDirectory
        self.conversationId = conversationId
        self.isHeadlessRunner = isHeadlessRunner
        self.startedAt = startedAt
    }
}

/// Pure, zero-dependency classifier for `agy` CLI invocations and their parent process chains.
/// Strictly extracts non-sensitive structural labels (skill/script basenames, host app bundle names,
/// and headless flag presence) without ever reading prompt text after `-p` / `--print` / `--prompt`.
public enum CLIRunnerClassifier {
    public struct AncestorProcess: Sendable, Equatable {
        public let executablePath: String?
        public let ucomm: String
        public let arguments: [String]

        public init(executablePath: String? = nil, ucomm: String, arguments: [String] = []) {
            self.executablePath = executablePath
            self.ucomm = ucomm
            self.arguments = arguments
        }
    }

    private static let shellRuntimes: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish",
    ]

    private static let jsRuntimes: Set<String> = [
        "node", "nodejs", "bun", "deno", "tsx", "ts-node",
    ]

    private static let scriptRuntimes: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish",
        "node", "nodejs", "bun", "deno", "tsx", "ts-node",
        "python", "python3", "ruby", "perl", "osascript",
    ]

    private static let wrapperBinaries: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish",
        "login", "tmux", "screen", "env", "nohup", "nice",
        "caffeinate", "timeout", "gtimeout", "script", "sudo", "su",
        "launchd", "xargs", "parallel", "watch", "entr",
    ]

    private static let scriptExtensions: Set<String> = [
        "sh", "bash", "zsh", "mjs", "cjs", "js", "ts", "mts", "cts", "py", "rb", "pl", "command", "scpt",
    ]

    private static let safeShellShortFlags: Set<Character> = [
        "e", "u", "x", "f", "n", "v", "l", "i", "a", "h", "B", "E", "H", "T", "p",
    ]

    private static let safeShellLongFlags: Set<String> = [
        "--noprofile", "--norc", "--login", "--posix", "--verbose", "--no-rcs",
    ]

    private static let safePythonShortFlags: Set<Character> = [
        "u", "B", "E", "I", "O", "P", "S", "s", "v", "q", "b", "d", "i", "x",
    ]

    private static let safePythonValueFlags: Set<String> = [
        "-W", "-X", "--check-hash-based-pycs",
    ]

    private static let safeJsZeroArgFlags: Set<String> = [
        "--experimental-strip-types", "--enable-source-maps", "--no-warnings",
        "--watch", "--smol", "--allow-all", "-A", "--no-check", "--transpile-only", "--esm",
    ]

    private static let safeJsValueFlags: Set<String> = [
        "-r", "--require", "--import", "--loader", "-C", "--conditions",
        "--env-file", "--preload", "--config",
    ]

    private static let safeRubyShortFlags: Set<Character> = [
        "w", "v", "d", "l", "n", "p", "a", "s", "S", "W",
    ]

    private static let safeRubyValueFlags: Set<String> = [
        "-I", "-r", "-C",
    ]

    private static let safePerlShortFlags: Set<Character> = [
        "w", "W", "t", "T", "l", "n", "p", "a", "s", "S", "v",
    ]

    private static let safePerlValueFlags: Set<String> = [
        "-I", "-M", "-m",
    ]

    private static let safeOsascriptValueFlags: Set<String> = [
        "-l", "-s",
    ]

    private static let appDisplayAliases: [String: String] = [
        "visual studio code": "VS Code",
        "visual studio code - insiders": "VS Code Insiders",
        "iterm2": "iTerm2",
        "iterm": "iTerm2",
        "terminal": "Terminal",
        "ghostty": "Ghostty",
        "warp": "Warp",
        "cursor": "Cursor",
        "zed": "Zed",
        "wezterm": "WezTerm",
        "wezterm-gui": "WezTerm",
        "alacritty": "Alacritty",
        "kitty": "kitty",
        "antigravity": "Antigravity",
        "windsurf": "Windsurf",
        "cmux": "cmux",
        "t3 code": "T3 Code",
    ]

    /// Returns true when `agy` argv indicates a non-interactive / headless runner invocation
    /// (`-p`, `--print`, `--print-timeout`, `--prompt`, or `acp` subcommand) rather than an idle interactive REPL.
    /// Never inspects or stores the prompt payload itself.
    public static func isHeadlessAgyArguments(_ args: [String]) -> Bool {
        guard args.count > 1 else { return false }
        var idx = 1
        while idx < args.count {
            let arg = args[idx]
            if arg == "--" {
                break
            }
            if arg == "-p" || arg == "--print" || arg == "--print-timeout" || arg == "--prompt" {
                return true
            }
            if arg.hasPrefix("-p=") || arg.hasPrefix("--print=") || arg.hasPrefix("--print-timeout=") || arg.hasPrefix("--prompt=") {
                return true
            }
            if idx == 1 && arg.lowercased() == "acp" {
                return true
            }
            // Skip known flags that take a separate value so a flag value cannot be misread as a subcommand.
            if arg == "--model" || arg == "--gemini-dir" || arg == "--gemini_dir"
                || arg == "--app-data-dir" || arg == "--app_data_dir"
                || arg == "--cwd" || arg == "--workspace" || arg == "--resume"
                || arg == "--settings" || arg == "--log-file" {
                idx += 2
                continue
            }
            idx += 1
        }
        return false
    }

    /// Extracts a concise, privacy-safe caller label from a script path:
    /// - `.../skills/<skill-name>/...` -> `<skill-name>` (e.g. `task-review`)
    /// - Otherwise -> script basename (e.g. `run-review.sh`)
    public static func callerLabelFromScriptPath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1024 else { return nil }
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let base = components.last, !base.isEmpty else { return nil }

        // Prefer `<skill-name>` when executed from a `skills/<skill-name>/...` layout.
        if components.count >= 3 {
            for i in 0..<(components.count - 2) {
                if components[i].lowercased() == "skills" {
                    let skillName = components[i + 1]
                    if let safe = sanitizeCallerLabel(skillName) {
                        return safe
                    }
                }
            }
        }

        return sanitizeCallerLabel(base)
    }

    /// Walks an ancestor chain (immediate parent first) to identify who launched `agy`.
    /// Prefers a concrete executing script/skill name over a generic host app (Terminal / Antigravity / Cursor).
    public static func callerLabelFromAncestorChain(_ chain: [AncestorProcess]) -> String? {
        var fallbackAppLabel: String? = nil

        for proc in chain {
            let binName = binaryBasename(executablePath: proc.executablePath, ucomm: proc.ucomm)
            let binLower = binName.lowercased()

            // 1. Check if a shell or script runtime is executing a concrete script file.
            if isScriptRuntime(binLower) {
                if let scriptPath = extractScriptPath(from: proc.arguments, runtime: binLower),
                   let label = callerLabelFromScriptPath(scriptPath) {
                    return label
                }
                continue
            }

            // 2. Skip generic wrappers / shells / multiplexers.
            if wrapperBinaries.contains(binLower) {
                continue
            }

            // 3. Extract `.app` bundle display name from executable path when available.
            if let execPath = proc.executablePath, let appName = appBundleName(from: execPath) {
                if fallbackAppLabel == nil {
                    fallbackAppLabel = normalizeHostAppLabel(appName)
                }
                // Keep walking briefly in case a skill script sits above, otherwise return immediately.
                return fallbackAppLabel
            }

            // 4. Non-wrapper named binary (e.g. `codex`, `claude`, `paseo`, `t3`, `make`, `npm`).
            if let safe = sanitizeCallerLabel(binName) {
                let normalized = appDisplayAliases[safe.lowercased()] ?? safe
                if fallbackAppLabel == nil {
                    fallbackAppLabel = normalized
                }
                return fallbackAppLabel
            }
        }

        return fallbackAppLabel
    }

    /// Formats a compact source line for CLI agents combining caller label and optional working directory basename.
    public static func formatCLISourceDetail(callerLabel: String?, workingDirectory: String?, zh: Bool) -> String {
        let caller = callerLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cwd = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasCaller = !caller.isEmpty
        let hasCwd = !cwd.isEmpty && cwd != "~" && cwd.lowercased() != caller.lowercased()

        if hasCaller && hasCwd {
            return zh ? "来源：CLI · \(caller)（\(cwd)）" : "Source: CLI · \(caller) (\(cwd))"
        }
        if hasCaller {
            return zh ? "来源：CLI · \(caller)" : "Source: CLI · \(caller)"
        }
        if hasCwd {
            return zh ? "来源：agy CLI（\(cwd)）" : "Source: agy CLI (\(cwd))"
        }
        return zh ? "来源：agy CLI" : "Source: agy CLI"
    }

    private static func isScriptRuntime(_ binLower: String) -> Bool {
        if scriptRuntimes.contains(binLower) { return true }
        if binLower.hasPrefix("python3.") || binLower.hasPrefix("node") && binLower.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) {
            return binLower == "node" || binLower.hasPrefix("python3.")
        }
        return false
    }

    private static func binaryBasename(executablePath: String?, ucomm: String) -> String {
        if let execPath = executablePath, !execPath.isEmpty {
            let base = URL(fileURLWithPath: execPath).lastPathComponent
            if !base.isEmpty { return base }
        }
        return ucomm.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func appBundleName(from execPath: String) -> String? {
        let normalized = execPath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        // Prefer the outermost `.app` bundle (so `Antigravity.app/.../Antigravity Helper.app/...` resolves to `Antigravity`).
        for comp in components {
            if comp.lowercased().hasSuffix(".app"), comp.count > 4 {
                let raw = String(comp.dropLast(4))
                if let safe = sanitizeCallerLabel(raw) {
                    return safe
                }
            }
        }
        return nil
    }

    private static func normalizeHostAppLabel(_ raw: String) -> String {
        appDisplayAliases[raw.lowercased()] ?? raw
    }

    /// Closed-world allowlist of harmless leading flags before a script path.
    /// Returns the number of tokens to advance (1 for zero-arg flag, 2 for value-taking flag),
    /// or `nil` for any unrecognized / inline-command flag (fail-closed: aborts script extraction).
    private static func allowedFlagAdvance(_ arg: String, runtime: String) -> Int? {
        guard arg.count >= 2 else { return nil }
        if shellRuntimes.contains(runtime) {
            if safeShellLongFlags.contains(arg) { return 1 }
            guard (arg.hasPrefix("-") || arg.hasPrefix("+")), !arg.hasPrefix("--") else { return nil }
            let body = arg.dropFirst()
            if body.allSatisfy({ safeShellShortFlags.contains($0) }) {
                return 1
            }
            // Value-taking shell option flags: `-o`, `+o`, `-O`, `+O`, or safe prefix ending in `o`/`O` (e.g. `-euo pipefail`).
            if let last = body.last, (last == "o" || last == "O"),
               body.dropLast().allSatisfy({ safeShellShortFlags.contains($0) }) {
                return 2
            }
            return nil
        }

        if runtime == "python" || runtime == "python3" || runtime.hasPrefix("python3.") {
            if safePythonValueFlags.contains(arg) { return 2 }
            if arg.hasPrefix("--check-hash-based-pycs=") { return 1 }
            guard arg.hasPrefix("-"), !arg.hasPrefix("--") else { return nil }
            let body = arg.dropFirst()
            if body.allSatisfy({ safePythonShortFlags.contains($0) }) {
                return 1
            }
            return nil
        }

        if jsRuntimes.contains(runtime) {
            if safeJsZeroArgFlags.contains(arg) { return 1 }
            if safeJsValueFlags.contains(arg) { return 2 }
            if arg.hasPrefix("--"), let eqIdx = arg.firstIndex(of: "=") {
                let flagName = String(arg[..<eqIdx])
                if safeJsValueFlags.contains(flagName) { return 1 }
            }
            return nil
        }

        if runtime == "ruby" {
            if safeRubyValueFlags.contains(arg) { return 2 }
            guard arg.hasPrefix("-"), !arg.hasPrefix("--") else { return nil }
            let body = arg.dropFirst()
            if body.allSatisfy({ safeRubyShortFlags.contains($0) }) {
                return 1
            }
            return nil
        }

        if runtime == "perl" {
            if safePerlValueFlags.contains(arg) { return 2 }
            guard arg.hasPrefix("-"), !arg.hasPrefix("--") else { return nil }
            let body = arg.dropFirst()
            if body.allSatisfy({ safePerlShortFlags.contains($0) }) {
                return 1
            }
            return nil
        }

        if runtime == "osascript" {
            if safeOsascriptValueFlags.contains(arg) { return 2 }
            return nil
        }

        return nil
    }

    private static func extractScriptPath(from args: [String], runtime: String) -> String? {
        guard args.count > 1 else { return nil }
        var idx = 1
        while idx < args.count {
            let arg = args[idx]
            if arg == "--" {
                idx += 1
                break
            }
            if arg.hasPrefix("-") || arg.hasPrefix("+") {
                guard let advance = allowedFlagAdvance(arg, runtime: runtime) else {
                    return nil
                }
                idx += advance
                continue
            }
            if looksLikeScriptPath(arg) {
                return arg
            }
            return nil
        }
        if idx < args.count, looksLikeScriptPath(args[idx]) {
            return args[idx]
        }
        return nil
    }

    private static func looksLikeScriptPath(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 1024 else { return false }
        if token.contains("\n") || token.contains("\r") { return false }
        let base = URL(fileURLWithPath: token).lastPathComponent
        guard !base.isEmpty, !base.hasPrefix(".") else { return false }
        // Defense-in-depth: reject inline command fragments (flags/shell syntax inside the filename component).
        if base.contains(" -") || base.contains("\t-")
            || base.contains(";") || base.contains("|") || base.contains("&")
            || base.contains("$") || base.contains("`") || base.contains("\"")
            || base.contains("'") || base.contains("<") || base.contains(">") {
            return false
        }
        let ext = URL(fileURLWithPath: token).pathExtension.lowercased()
        if scriptExtensions.contains(ext) && !token.hasPrefix("http://") && !token.hasPrefix("https://") {
            return true
        }
        if token.contains("/") && !token.hasPrefix("http://") && !token.hasPrefix("https://") {
            return !base.contains(" ")
        }
        return false
    }

    private static func sanitizeCallerLabel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return nil }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        return trimmed
    }
}
