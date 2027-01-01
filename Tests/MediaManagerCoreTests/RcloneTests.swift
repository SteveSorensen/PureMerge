import Foundation
import MediaManagerCore
import Testing

@Suite("Google Drive / rclone Integration Suite")
struct RcloneTests {

    @Test("RcloneEndpoint distinguishes local paths from rclone remotes and round-trips URLs cleanly")
    func endpointRoundTrip() {
        #expect(RcloneEndpoint.isRemotePath("gdrive:") == true)
        #expect(RcloneEndpoint.isRemotePath("gdrive:Photos/2026") == true)
        #expect(RcloneEndpoint.isRemotePath("my_drive:Folder With Spaces/Sub") == true)
        #expect(RcloneEndpoint.isRemotePath("/Users/Steve/GitHub") == false)
        #expect(RcloneEndpoint.isRemotePath("~/Documents") == false)

        let rootURL = RcloneEndpoint.url(from: "gdrive:")
        #expect(rootURL.scheme == "rclone")
        #expect(RcloneEndpoint.rcloneSpec(from: rootURL) == "gdrive:")

        let subURL = RcloneEndpoint.url(from: "gdrive:Photos/Summer Trip")
        #expect(RcloneEndpoint.rcloneSpec(from: subURL) == "gdrive:Photos/Summer Trip")

        let appended = RcloneEndpoint.appending(relativePath: "Album 1/img.jpg", to: subURL)
        #expect(RcloneEndpoint.rcloneSpec(from: appended) == "gdrive:Photos/Summer Trip/Album 1/img.jpg")

        let cloudPath = "/Users/Steve/Library/CloudStorage/GoogleDrive-steve@gmail.com/My Drive/Jellyfin"
        #expect(RcloneEndpoint.isCloudStorageGoogleDrivePath(cloudPath) == true)
        let remotes = [RcloneRemote(name: "gdrive", type: "drive")]
        #expect(RcloneEndpoint.suggestedRcloneSpec(forCloudStoragePath: cloudPath, remotes: remotes) == "gdrive:Jellyfin")
        #expect(RcloneEndpoint.remoteName(from: "gdrive:Jellyfin") == "gdrive")
    }

    @Test("RcloneService parses listremotes --long output and prioritizes Google Drive remotes")
    func parseListRemotes() {
        let sample = """
        s3backup: s3
        gdrive:   drive
        nas:      sftp
        """
        let remotes = RcloneService.parseListRemotesLong(sample)
        #expect(remotes.count == 3)
        #expect(remotes[0].name == "gdrive")
        #expect(remotes[0].isGoogleDrive == true)
        #expect(remotes[0].rootSpec == "gdrive:")
    }

    @Test("RcloneService parses rclone lsjson output and prunes excluded directory children")
    func parseLsJsonAndPruneRules() throws {
        let json = """
        [
          {"Path":"Docs","Name":"Docs","Size":-1,"ModTime":"2026-12-20T10:00:00Z","IsDir":true},
          {"Path":"Docs/Plan.md","Name":"Plan.md","Size":2048,"ModTime":"2026-12-20T10:05:00.123Z","IsDir":false},
          {"Path":".git","Name":".git","Size":-1,"ModTime":"2026-12-20T10:00:00Z","IsDir":true},
          {"Path":".git/HEAD","Name":"HEAD","Size":23,"ModTime":"2026-12-20T10:00:00Z","IsDir":false}
        ]
        """
        let rootURL = RcloneEndpoint.url(from: "gdrive:Work")
        let entries = try RcloneService.parseLsJson(
            Data(json.utf8),
            rootURL: rootURL,
            pruneRules: ExclusionRule.defaultGlobalRules
        )

        #expect(entries.count == 3) // Docs, Docs/Plan.md, .git (pruned .git/HEAD)
        let plan = entries.first { $0.relativePath == "Docs/Plan.md" }
        #expect(plan?.size == 2048)
        #expect(plan?.isDirectory == false)
        #expect(RcloneEndpoint.rcloneSpec(from: plan!.fullURL) == "gdrive:Work/Docs/Plan.md")
        #expect(entries.contains { $0.relativePath == ".git/HEAD" } == false)
    }
}
