import Foundation

extension Notification.Name {
    static let openVibeServerStateChanged = Notification.Name("openvibe.server.state.changed")
}

enum ServerState: Equatable {
    case stopped
    case starting
    case runningManaged
    case runningExternal
    case failed(String)
}

enum ServerControllerError: LocalizedError {
    case scriptNotFound
    case failedToStart(String)

    var errorDescription: String? {
        switch self {
        case .scriptNotFound:
            return "Could not find scripts/run-server. Set OPENVIBE_SERVER_SCRIPT or run from the repo root."
        case .failedToStart(let message):
            return "Failed to start server: \(message)"
        }
    }
}

final class ServerController {
    private var process: Process?
    private var outputBuffer = Data()
    private var stateValue: ServerState = .stopped
    private var isStopping = false

    var isRunning: Bool {
        switch state {
        case .runningManaged, .runningExternal, .starting:
            return true
        case .stopped, .failed:
            return false
        }
    }

    var state: ServerState {
        if process?.isRunning == true {
            return stateValue == .starting ? .starting : .runningManaged
        }
        return stateValue
    }

    func start(host: String, port: Int, releaseExistingPort: Bool = false) throws {
        guard !isRunning else { return }
        isStopping = false
        if releaseExistingPort {
            releasePort(port)
        }
        if isHealthy(host: host, port: port) {
            setState(.runningExternal)
            return
        }

        guard let scriptURL = resolveServerScript() else {
            setState(.failed(ServerControllerError.scriptNotFound.localizedDescription))
            throw ServerControllerError.scriptNotFound
        }

        let process = Process()
        process.executableURL = scriptURL
        process.currentDirectoryURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent()

        var env = ProcessInfo.processInfo.environment
        env["OPENVIBE_HOST"] = host
        env["OPENVIBE_PORT"] = "\(port)"
        process.environment = env

        outputBuffer.removeAll()
        let outputPipe = Pipe()
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.outputBuffer.append(data)
            }
        }
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                outputPipe.fileHandleForReading.readabilityHandler = nil
                let expectedStop = self?.isStopping == true
                let message = self?.recentOutputMessage() ?? "server process exited"
                self?.process = nil
                self?.isStopping = false
                self?.setState(expectedStop ? .stopped : .failed(message))
            }
        }

        do {
            try process.run()
        } catch {
            setState(.failed(error.localizedDescription))
            throw ServerControllerError.failedToStart(error.localizedDescription)
        }

        self.process = process
        setState(.starting)
        pollManagedHealth(host: host, port: port, process: process)
    }

    func stop() {
        guard let process else {
            setState(.stopped)
            return
        }
        if process.isRunning {
            isStopping = true
            process.terminate()
        }
        self.process = nil
        setState(.stopped)
    }

    func refreshExternalState(host: String, port: Int) {
        guard process?.isRunning != true else { return }
        if isHealthy(host: host, port: port) {
            if stateValue != .runningExternal {
                setState(.runningExternal)
            }
        } else if stateValue == .runningExternal {
            setState(.stopped)
        }
    }

    private func resolveServerScript() -> URL? {
        let env = ProcessInfo.processInfo.environment
        if let override = env["OPENVIBE_SERVER_SCRIPT"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }

        let cwd = FileManager.default.currentDirectoryPath
        let cwdCandidate = URL(fileURLWithPath: cwd).appendingPathComponent("scripts/run-server")
        if FileManager.default.isExecutableFile(atPath: cwdCandidate.path) {
            return cwdCandidate
        }

        var url = Bundle.main.bundleURL
        for _ in 0..<6 {
            let candidate = url.appendingPathComponent("scripts/run-server")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private func releasePort(_ port: Int) {
        let pids = listeningPIDs(port: port)
        for pid in pids {
            guard pid != ProcessInfo.processInfo.processIdentifier else { continue }
            kill(pid, SIGTERM)
        }

        if !pids.isEmpty {
            Thread.sleep(forTimeInterval: 0.5)
        }

        for pid in listeningPIDs(port: port) {
            guard pid != ProcessInfo.processInfo.processIdentifier else { continue }
            kill(pid, SIGKILL)
        }
    }

    private func listeningPIDs(port: Int) -> [pid_t] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-tiTCP:\(port)", "-sTCP:LISTEN"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func setState(_ state: ServerState) {
        guard stateValue != state else { return }
        stateValue = state
        NotificationCenter.default.post(name: .openVibeServerStateChanged, object: self)
    }

    private func pollManagedHealth(host: String, port: Int, process: Process, attempt: Int = 0) {
        let delay = attempt < 10 ? 1.5 : 5.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak process] in
            guard let self,
                  let process,
                  self.process === process,
                  process.isRunning,
                  self.stateValue == .starting
            else {
                return
            }

            if self.isHealthy(host: host, port: port) {
                self.setState(.runningManaged)
                return
            }

            self.pollManagedHealth(host: host, port: port, process: process, attempt: attempt + 1)
        }
    }

    private func isHealthy(host: String, port: Int) -> Bool {
        guard let url = URL(string: "http://\(host):\(port)/health") else {
            return false
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 0.8

        let semaphore = DispatchSemaphore(value: 0)
        var healthy = false
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               data != nil {
                healthy = true
            }
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 1.0)
        return healthy
    }

    private func recentOutputMessage() -> String {
        guard !outputBuffer.isEmpty else {
            return "server process exited without output"
        }
        let output = String(data: outputBuffer, encoding: .utf8) ?? "server process exited"
        let lines = output
            .split(separator: "\n")
            .suffix(8)
            .map(String.init)
        return lines.joined(separator: "\n")
    }
}
