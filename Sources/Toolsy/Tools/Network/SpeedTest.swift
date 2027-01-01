import Foundation
import ToolsyShared

/// Rates in bits per second, latency in milliseconds and responsiveness in round trips per minute, as networkQuality
/// reports them. Nothing identifying the connection or the test server goes into the history.
nonisolated struct SpeedResult: Codable, Equatable, Sendable {
    var date: Date
    var download: Double
    var upload: Double
    var responsiveness: Double
    var latency: Double

    enum Use {
        case ultraHD, hd, browsing, messaging
    }

    var suitableFor: Use {
        switch download {
        case 25_000_000...: .ultraHD
        case 5_000_000...: .hd
        case 1_000_000...: .browsing
        default: .messaging
        }
    }

    private struct Report: Decodable {
        var dl_throughput: Double
        var ul_throughput: Double
        var responsiveness: Double
        var base_rtt: Double
        var error_code: Int?
    }

    var isValid: Bool {
        download > 0 && upload > 0 && responsiveness > 0 && latency >= 0
            && [download, upload, responsiveness, latency, date.timeIntervalSince1970].allSatisfy(\.isFinite)
    }

    static func parse(_ data: Data, at date: Date = .now) throws -> Self {
        let report = try JSONDecoder().decode(Report.self, from: data)
        let result = Self(date: date, download: report.dl_throughput, upload: report.ul_throughput,
                          responsiveness: report.responsiveness, latency: report.base_rtt)
        guard result.isValid, report.error_code ?? 0 == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    @concurrent static func measure() async throws -> Self {
        // Computer-readable mode returns a single report at the end. During the test we show the Mac's live rates.
        let result = try await ProcessRunner.run(.init(executable: URL(filePath: "/usr/bin/networkQuality"),
                                                       arguments: ["-M", "20", "-c"], timeout: 30))
        guard result.succeeded else { throw URLError(result.timedOut ? .timedOut : .cannotConnectToHost) }
        return try parse(result.stdout)
    }
}

nonisolated struct SpeedHistory: Codable, Equatable, Sendable {
    private var version = 1
    private(set) var results: [SpeedResult] = []

    mutating func append(_ result: SpeedResult) {
        results.append(result)
        results = Array(results.suffix(30))
    }

    @concurrent static func load(from file: URL) async throws -> Self {
        guard var history = try ToolFile.read(Self.self, from: file) else { return Self() }
        guard history.version == 1, history.results.allSatisfy(\.isValid) else { throw CocoaError(.fileReadCorruptFile) }
        history.results = Array(history.results.suffix(30))
        return history
    }

    @concurrent func save(to file: URL) async throws {
        try ToolFile.write(JSONEncoder().encode(self), to: file, replacing: true)
    }
}

extension SpeedResult {
    @MainActor var meaning: String {
        switch suitableFor {
        case .ultraHD: String(localized: "Fast enough for 4K video")
        case .hd: String(localized: "Fast enough for HD video")
        case .browsing: String(localized: "Fast enough for browsing")
        case .messaging: String(localized: "Best for text messages")
        }
    }

    @MainActor var idle: String {
        let value = latency.formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "\(value) ms")
    }

    @MainActor var rpm: String {
        let value = responsiveness.formatted(.number.precision(.fractionLength(0)))
        return String(localized: "\(value) RPM")
    }
}
