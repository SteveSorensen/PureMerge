import Foundation
import MediaManagerCore
import Testing

@Suite("Network Quality")
struct NetworkQualityTests {
    @Test("Parses standard macOS networkQuality -c JSON output")
    func parseStandardOutput() throws {
        let json = """
        {
          "base_rtt": 14.2,
          "dl_throughput": 425500000,
          "ul_throughput": 182300000,
          "responsiveness": 920,
          "interface_name": "en0"
        }
        """
        let sample = try NetworkQualityService.parseJSON(Data(json.utf8))
        #expect(abs(sample.downloadMbps - 425.5) < 0.01)
        #expect(abs(sample.uploadMbps - 182.3) < 0.01)
        #expect(sample.responsivenessRPM == 920)
        #expect(sample.rating == .high)
        #expect(sample.baseRTTms == 14.2)
        #expect(sample.interfaceName == "en0")
    }

    @Test("Falls back to dl/ul responsiveness when overall responsiveness is omitted")
    func parseDirectionalResponsiveness() throws {
        let json = """
        {
          "dl_throughput": 120000000,
          "ul_throughput": 40000000,
          "dl_responsiveness": 500,
          "ul_responsiveness": 300
        }
        """
        let sample = try NetworkQualityService.parseJSON(Data(json.utf8))
        #expect(sample.responsivenessRPM == 400)
        #expect(sample.downloadResponsivenessRPM == 500)
        #expect(sample.uploadResponsivenessRPM == 300)
        #expect(sample.rating == .medium)
    }

    @Test("Maps RPM thresholds to High, Medium, and Low ratings")
    func ratingBuckets() {
        #expect(NetworkQualityRating.from(rpm: 800) == .high)
        #expect(NetworkQualityRating.from(rpm: 1200) == .high)
        #expect(NetworkQualityRating.from(rpm: 799) == .medium)
        #expect(NetworkQualityRating.from(rpm: 200) == .medium)
        #expect(NetworkQualityRating.from(rpm: 199) == .low)
        #expect(NetworkQualityRating.from(rpm: 0) == .low)
    }
}
