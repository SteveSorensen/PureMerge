import Foundation

public enum NetworkQualityRating: String, Codable, Hashable, Sendable {
    case high = "High"
    case medium = "Medium"
    case low = "Low"

    /// Matches Apple's native `networkQuality` responsiveness (RPM) rating buckets.
    public static func from(rpm: Int) -> NetworkQualityRating {
        if rpm >= 800 { return .high }
        if rpm >= 200 { return .medium }
        return .low
    }
}

public struct NetworkQualitySample: Identifiable, Codable, Equatable, Sendable {
    public var id: Date { measuredAt }
    public let downloadMbps: Double
    public let uploadMbps: Double
    public let responsivenessRPM: Int
    public let downloadResponsivenessRPM: Int?
    public let uploadResponsivenessRPM: Int?
    public let baseRTTms: Double?
    public let interfaceName: String?
    public let measuredAt: Date

    public var rating: NetworkQualityRating {
        NetworkQualityRating.from(rpm: responsivenessRPM)
    }

    public init(
        downloadMbps: Double,
        uploadMbps: Double,
        responsivenessRPM: Int,
        downloadResponsivenessRPM: Int? = nil,
        uploadResponsivenessRPM: Int? = nil,
        baseRTTms: Double? = nil,
        interfaceName: String? = nil,
        measuredAt: Date = Date()
    ) {
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.responsivenessRPM = responsivenessRPM
        self.downloadResponsivenessRPM = downloadResponsivenessRPM
        self.uploadResponsivenessRPM = uploadResponsivenessRPM
        self.baseRTTms = baseRTTms
        self.interfaceName = interfaceName
        self.measuredAt = measuredAt
    }
}

public enum NetworkQualityError: LocalizedError, Sendable {
    case binaryNotFound
    case executionFailed(String)
    case invalidOutput(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "macOS networkQuality tool was not found at /usr/bin/networkQuality."
        case .executionFailed(let message):
            return message.isEmpty ? "networkQuality failed to complete." : message
        case .invalidOutput(let detail):
            return "Could not parse networkQuality output: \(detail)"
        }
    }
}

public struct NetworkQualityService: Sendable {
    public let executablePath: String

    public init(executablePath: String = "/usr/bin/networkQuality") {
        self.executablePath = executablePath
    }

    private struct RawOutput: Decodable {
        let dl_throughput: Double?
        let ul_throughput: Double?
        let responsiveness: Double?
        let dl_responsiveness: Double?
        let ul_responsiveness: Double?
        let base_rtt: Double?
        let interface_name: String?
    }

    /// Parses the JSON output produced by `/usr/bin/networkQuality -c`.
    public static func parseJSON(_ data: Data, measuredAt: Date = Date()) throws -> NetworkQualitySample {
        // Trim any non-JSON preamble/suffix if present
        let rawText = String(data: data, encoding: .utf8) ?? ""
        let jsonData: Data
        if let start = rawText.firstIndex(of: "{"), let end = rawText.lastIndex(of: "}"), start <= end {
            jsonData = Data(rawText[start...end].utf8)
        } else {
            throw NetworkQualityError.invalidOutput("No JSON object returned.")
        }

        let decoded: RawOutput
        do {
            decoded = try JSONDecoder().decode(RawOutput.self, from: jsonData)
        } catch {
            throw NetworkQualityError.invalidOutput(error.localizedDescription)
        }

        guard let dlBps = decoded.dl_throughput, let ulBps = decoded.ul_throughput else {
            throw NetworkQualityError.invalidOutput("Missing dl_throughput or ul_throughput fields.")
        }

        let dlRPM = decoded.dl_responsiveness.map { Int($0.rounded()) }
        let ulRPM = decoded.ul_responsiveness.map { Int($0.rounded()) }
        let overallRPM: Int
        if let resp = decoded.responsiveness {
            overallRPM = Int(resp.rounded())
        } else if let dl = dlRPM, let ul = ulRPM {
            overallRPM = Int((Double(dl + ul) / 2.0).rounded())
        } else if let dl = dlRPM {
            overallRPM = dl
        } else if let ul = ulRPM {
            overallRPM = ul
        } else {
            overallRPM = 0
        }

        return NetworkQualitySample(
            downloadMbps: max(0, dlBps / 1_000_000.0),
            uploadMbps: max(0, ulBps / 1_000_000.0),
            responsivenessRPM: max(0, overallRPM),
            downloadResponsivenessRPM: dlRPM,
            uploadResponsivenessRPM: ulRPM,
            baseRTTms: decoded.base_rtt,
            interfaceName: decoded.interface_name,
            measuredAt: measuredAt
        )
    }

    /// Runs macOS's native `/usr/bin/networkQuality -c -M <maxRuntimeSeconds>` off the main thread.
    public func runTest(maxRuntimeSeconds: Int = 12) async throws -> NetworkQualitySample {
        let path = executablePath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw NetworkQualityError.binaryNotFound
        }

        let clampedMax = max(5, min(60, maxRuntimeSeconds))

        let outputData: Data = try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-c", "-M", "\(clampedMax)"]

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            try process.run()

            return try await withTaskCancellationHandler {
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()

                if Task.isCancelled {
                    throw CancellationError()
                }

                guard process.terminationStatus == 0 else {
                    let errStr = String(data: errData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    throw NetworkQualityError.executionFailed(errStr)
                }
                return outData
            } onCancel: {
                if process.isRunning {
                    process.terminate()
                }
            }
        }.value

        return try Self.parseJSON(outputData)
    }
}
