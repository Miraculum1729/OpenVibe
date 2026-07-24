import Foundation

final class ClaudeCodeService {
    enum Status: Equatable {
        case notInstalled
        case installed(version: String)
    }

    /// Common locations where claude CLI may be installed.
    private static let searchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "\(NSHomeDirectory())/.local/bin",
        "\(NSHomeDirectory())/.npm-global/bin",
        "\(NSHomeDirectory())/.nvm/versions/node/\(nodeVersion())/bin",
    ]

    private static let extraPath = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:\(NSHomeDirectory())/.npm-global/bin"

    /// Extend PATH so `claude` is found regardless of how the app was launched.
    private static func extendedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(extraPath):\(currentPath)"
        return env
    }

    private static func nodeVersion() -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["node", "--version"]
        task.environment = extendedEnvironment()
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return ""
        }
    }

    /// Try to locate the claude binary by checking common paths and PATH lookup.
    private static func resolveClaudePath() -> URL? {
        // First try direct PATH lookup with extended PATH
        let env = extendedEnvironment()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["which", "claude"]
        task.environment = env
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
            task.waitUntilExit()
            if task.terminationStatus == 0 {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !path.isEmpty {
                    return URL(fileURLWithPath: path)
                }
            }
        } catch {}

        // Fallback: check common locations directly
        for dir in searchPaths {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("claude")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    static func checkInstallation() -> Status {
        guard let binaryPath = resolveClaudePath() else { return .notInstalled }

        let process = Process()
        process.executableURL = binaryPath
        process.arguments = ["--version"]
        process.environment = extendedEnvironment()

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        do {
            try process.run()
            process.waitUntilExit()

            guard process.terminationStatus == 0 else { return .notInstalled }
            let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let version = output.components(separatedBy: "\n").first.map { String($0) } ?? output
            return version.isEmpty ? .notInstalled : .installed(version: version)
        } catch {
            return .notInstalled
        }
    }

    @discardableResult
    static func execute(
        prompt: String,
        workingDirectory: String,
        completion: @escaping (Bool, String) -> Void
    ) -> Process {
        let process = Process()
        process.executableURL = resolveClaudePath() ?? URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = process.executableURL?.lastPathComponent == "env"
            ? ["claude", "-p", prompt, "--permission-mode", "acceptEdits"]
            : ["-p", prompt, "--permission-mode", "acceptEdits"]
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        process.environment = extendedEnvironment()

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
                let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: outputData, encoding: .utf8) ?? ""
                let errorOutput = String(data: errorData, encoding: .utf8) ?? ""
                let combinedOutput = [output, errorOutput]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                DispatchQueue.main.async {
                    completion(process.terminationStatus == 0, combinedOutput)
                }
            } catch {
                DispatchQueue.main.async {
                    completion(false, error.localizedDescription)
                }
            }
        }

        return process
    }
}
