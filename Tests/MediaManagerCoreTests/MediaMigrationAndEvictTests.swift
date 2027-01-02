import Foundation
import MediaManagerCore
import Testing

@Suite("Media Migration & Cloud Evict")
struct MediaMigrationAndEvictTests {
    @Test("MediaMigrationAvailability only surfaces when all 3 prerequisites exist")
    func availabilityGate() {
        #expect(MediaMigrationAvailability(hasExternalDrives: true, hasGoogleDriveRclone: true, hasJellyfin: true).isAvailable == true)
        #expect(MediaMigrationAvailability(hasExternalDrives: false, hasGoogleDriveRclone: true, hasJellyfin: true).isAvailable == false)
        #expect(MediaMigrationAvailability(hasExternalDrives: true, hasGoogleDriveRclone: false, hasJellyfin: true).isAvailable == false)
        #expect(MediaMigrationAvailability(hasExternalDrives: true, hasGoogleDriveRclone: true, hasJellyfin: false).isAvailable == false)
        #expect(MediaMigrationAvailability(hasExternalDrives: false, hasGoogleDriveRclone: false, hasJellyfin: false).isAvailable == false)
    }

    @Test("No-run blackout window handles both daytime (4 PM - 10 PM) and overnight ranges")
    func blackoutWindowLogic() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!

        func dateAt(hour: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: hour, minute: 15))!
        }

        // Daytime blackout: 16:00 - 22:00
        let daytime = MediaMigrationConfig(blackoutEnabled: true, blackoutStartHour: 16, blackoutEndHour: 22)
        #expect(daytime.isInBlackoutWindow(at: dateAt(hour: 15), calendar: cal) == false)
        #expect(daytime.isInBlackoutWindow(at: dateAt(hour: 16), calendar: cal) == true)
        #expect(daytime.isInBlackoutWindow(at: dateAt(hour: 21), calendar: cal) == true)
        #expect(daytime.isInBlackoutWindow(at: dateAt(hour: 22), calendar: cal) == false)

        // Overnight blackout: 22:00 - 06:00
        let overnight = MediaMigrationConfig(blackoutEnabled: true, blackoutStartHour: 22, blackoutEndHour: 6)
        #expect(overnight.isInBlackoutWindow(at: dateAt(hour: 21), calendar: cal) == false)
        #expect(overnight.isInBlackoutWindow(at: dateAt(hour: 23), calendar: cal) == true)
        #expect(overnight.isInBlackoutWindow(at: dateAt(hour: 2), calendar: cal) == true)
        #expect(overnight.isInBlackoutWindow(at: dateAt(hour: 6), calendar: cal) == false)

        // Disabled blackout
        let disabled = MediaMigrationConfig(blackoutEnabled: false, blackoutStartHour: 16, blackoutEndHour: 22)
        #expect(disabled.isInBlackoutWindow(at: dateAt(hour: 18), calendar: cal) == false)
    }

    @Test("Jellyfin collection.xml updater rewrites exact XML-escaped movie paths")
    func collectionXMLRewrite() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("MediaManagerColTest-\(UUID().uuidString)")
        let boxsetDir = tmp.appendingPathComponent("collections/Fast & Furious [boxset]")
        try FileManager.default.createDirectory(at: boxsetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let xmlFile = boxsetDir.appendingPathComponent("collection.xml")
        let original = """
        <?xml version="1.0" encoding="utf-8"?>
        <Item>
          <CollectionItems>
            <CollectionItem>
              <Path>/Volumes/Media 2/DVD/Fast &amp; Furious.m4v</Path>
            </CollectionItem>
          </CollectionItems>
        </Item>
        """
        try original.write(to: xmlFile, atomically: true, encoding: .utf8)

        let updatedCount = MediaMigrationEngine.updateJellyfinCollections(
            oldPath: "/Volumes/Media 2/DVD/Fast & Furious.m4v",
            newPath: "/Users/Steve/Mounts/Jellyfin/DVD/Fast & Furious.mp4",
            jellyfinDataDir: tmp.path
        )
        #expect(updatedCount == 1)

        let rewritten = try String(contentsOf: xmlFile, encoding: .utf8)
        #expect(rewritten.contains("<Path>/Users/Steve/Mounts/Jellyfin/DVD/Fast &amp; Furious.mp4</Path>"))
        #expect(!rewritten.contains("/Volumes/Media 2/DVD/Fast &amp; Furious.m4v"))
    }

    @Test("MediaMigrationStore round-trips queue state and daily quota")
    func migrationStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("MediaManagerStore-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = MediaMigrationStore(fileURL: tmp)
        var state = MediaMigrationState()
        state.config.transcodeMinSizeGB = 3.5
        state.items = [
            MediaMigrationItem(
                filename: "2 Guns.m4v",
                sourcePath: "/Volumes/Media 2/DVD/2 Guns.m4v",
                originalSizeBytes: 6_500_000_000,
                autoTranscode: true,
                stage: .completed,
                transcodedSizeBytes: 1_950_000_000,
                remoteFilename: "2 Guns.mp4"
            )
        ]
        state.dailyUploadedBytes["2026-12-31"] = 1_950_000_000
        try store.save(state)

        let loaded = store.load()
        #expect(loaded.config.transcodeMinSizeGB == 3.5)
        #expect(loaded.items.count == 1)
        #expect(loaded.items[0].bytesSaved == 4_550_000_000)
        #expect(loaded.dailyUploadedBytes["2026-12-31"] == 1_950_000_000)
    }

    @Test("CloudEvictService lstatInfo inspects regular files without downloading")
    func cloudEvictLstat() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("MediaManagerEvict-\(UUID().uuidString).bin")
        try Data(repeating: 0xAB, count: 4096).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let info = CloudEvictService.lstatInfo(forPath: tmp.path)
        #expect(info != nil)
        #expect(info?.isRegularFile == true)
        #expect(info?.isDataless == false)
        #expect(info?.logicalBytes == 4096)
        #expect((info?.allocatedBytes ?? 0) >= 4096)
    }

    @Test("rclone and ffmpeg progress parsers extract accurate percentages for progress bars")
    func progressParsers() {
        let rcloneLine = "Transferred:   \t      576 MiB / 1.819 GiB, 31%, 905.298 KiB/s, ETA 24m15s"
        let parsed = MediaMigrationEngine.parseRcloneProgress(from: rcloneLine)
        #expect(parsed != nil)
        #expect(abs((parsed?.fraction ?? 0) - 0.31) < 0.001)
        #expect(parsed?.summary.contains("905.298 KiB/s") == true)

        // File-count and Checks lines MUST be ignored so progress bar never flashes to 0% or 100%
        let countLine = "Transferred:            0 / 1, 0%"
        #expect(MediaMigrationEngine.parseRcloneProgress(from: countLine) == nil)
        let checksLine = "Checks:                 5 / 5, 100%, Listed 17"
        #expect(MediaMigrationEngine.parseRcloneProgress(from: checksLine) == nil)

        let ffmpegLine = "frame=151465 fps=345 q=-0.0 size= 1822209KiB time=01:00:00.50 bitrate=2362.5kbits/s speed=14.4x"
        #expect(abs((MediaMigrationEngine.parseFFmpegTimeSeconds(from: ffmpegLine) ?? 0) - 3600.5) < 0.01)
        #expect(MediaMigrationEngine.parseFFmpegSpeed(from: ffmpegLine) == "14.4x")
    }

    @Test("Rolling 24-hour upload quota spans midnight and computes exact next availability time")
    func rolling24HourQuotaTracking() {
        let base = Date(timeIntervalSince1970: 1_798_800_000)
        var state = MediaMigrationState()
        let cap: Int64 = 680_000_000_000

        // Upload 400 GB at T+0h, 300 GB at T+6h -> total 700 GB (over 680 GB cap)
        state.recordUpload(bytes: 400_000_000_000, at: base)
        state.recordUpload(bytes: 300_000_000_000, at: base.addingTimeInterval(6 * 3600))

        // At T+10h (even if across midnight), rolling 24h is still 700 GB
        let checkAt10h = base.addingTimeInterval(10 * 3600)
        #expect(state.uploadedBytesLast24Hours(at: checkAt10h) == 700_000_000_000)

        // Next available slot should be when the first 400 GB ages out at T+24h
        let nextSlot = state.nextQuotaAvailabilityDate(capBytes: cap, at: checkAt10h)
        #expect(nextSlot == base.addingTimeInterval(24 * 3600))

        // At T+24h+1s, the first 400 GB has aged out -> 300 GB remaining (under cap)
        let afterExpiry = base.addingTimeInterval(24 * 3600 + 1)
        #expect(state.uploadedBytesLast24Hours(at: afterExpiry) == 300_000_000_000)
        #expect(state.nextQuotaAvailabilityDate(capBytes: cap, at: afterExpiry) == nil)
    }

    @Test("Google Drive 403 upload quota errors are detected without false positives")
    func googleQuotaErrorDetection() {
        let rcloneQuotaErr = "ERROR : movie.mp4: Failed to copy: googleapi: Error 403: User rate limit exceeded., userRateLimitExceeded"
        let rcloneStopErr = "Fatal error: upload limit reached (--drive-stop-on-upload-limit)"
        let normalNetErr = "ERROR : movie.mp4: Failed to copy: dial tcp: lookup www.googleapis.com: no such host"

        #expect(MediaMigrationEngine.isGoogleUploadQuotaError(rcloneQuotaErr) == true)
        #expect(MediaMigrationEngine.isGoogleUploadQuotaError(rcloneStopErr) == true)
        #expect(MediaMigrationEngine.isGoogleUploadQuotaError(normalNetErr) == false)
    }
}
