import Foundation
import MediaManagerCore
import Testing

@Suite("Jellyfin Integration Suite")
struct JellyfinTests {

    @Test("Disk-vs-Jellyfin validation identifies unindexed files on disk and orphaned Jellyfin items")
    func diskVsJellyfinValidation() {
        let root = "/Volumes/Media 2/Movies"
        let diskPaths = [
            "/Volumes/Media 2/Movies/Dune (2021)/Dune.mkv",
            "/Volumes/Media 2/Movies/Arrival (2016)/Arrival.mp4",
            "/Volumes/Media 2/Movies/New Release (2026)/New Release.mkv"
        ]
        let indexedPaths = [
            "/Volumes/Media 2/Movies/Dune (2021)/Dune.mkv",
            "/Volumes/Media 2/Movies/Arrival (2016)/Arrival.mp4",
            "/Volumes/Media 2/Movies/Deleted Film (2010)/Deleted Film.mkv"
        ]

        let report = JellyfinService.compareDiskPaths(diskPaths, indexedPaths: indexedPaths, rootPrefix: root)
        #expect(report.diskCount == 3)
        #expect(report.indexedCount == 3)
        #expect(report.isInSync == false)
        #expect(report.missingFromJellyfin == ["New Release (2026)/New Release.mkv"])
        #expect(report.orphanedInJellyfin == ["Deleted Film (2010)/Deleted Film.mkv"])
    }

    @Test("Franchise collection audit detects new collections and missing movies in existing box sets")
    func franchiseCollectionsAudit() {
        let movies = [
            JellyfinMovieItem(id: "1", name: "Star Wars: A New Hope", path: nil, productionYear: 1977),
            JellyfinMovieItem(id: "2", name: "Star Wars: The Empire Strikes Back", path: nil, productionYear: 1980),
            JellyfinMovieItem(id: "3", name: "Toy Story 2", path: nil, productionYear: 1999),
            JellyfinMovieItem(id: "4", name: "Toy Story 3", path: nil, productionYear: 2010),
            JellyfinMovieItem(id: "5", name: "Standalone Movie", path: nil, productionYear: 2020)
        ]
        let existingSets = [
            JellyfinBoxSet(id: "box-1", name: "Star Wars Collection", childIDs: ["1"])
        ]

        let suggestions = JellyfinService.computeCollectionSuggestions(movies: movies, existingBoxSets: existingSets)
        #expect(suggestions.count == 2)

        let starWars = suggestions.first { $0.name == "Star Wars Collection" }
        #expect(starWars?.existingBoxSetID == "box-1")
        #expect(starWars?.missingMovieIDs == ["2"])

        let toyStory = suggestions.first { $0.name == "Toy Story Collection" }
        #expect(toyStory?.isNewCollection == true)
        #expect(toyStory?.missingMovieIDs == ["3", "4"])
    }

    @Test("Virtual folder matcher detects Jellyfin libraries pointing to a moved local folder")
    func findLibrariesUsingMovedPath() {
        let folders = [
            JellyfinVirtualFolder(name: "Movies", locations: ["/Volumes/Media 2/Movies"]),
            JellyfinVirtualFolder(name: "Downloads", locations: ["/Volumes/Media 1/Downloads"]),
            JellyfinVirtualFolder(name: "TV Shows", locations: ["/Volumes/Media 2/TV Shows"])
        ]

        let matches = JellyfinService.findLibrariesUsingPath("/Volumes/Media 1/Downloads", in: folders)
        #expect(matches.count == 1)
        #expect(matches[0].library.name == "Downloads")
        #expect(matches[0].matchedLocation == "/Volumes/Media 1/Downloads")

        let noMatches = JellyfinService.findLibrariesUsingPath("/Volumes/Media 1/Unrelated", in: folders)
        #expect(noMatches.isEmpty)
    }

    @Test("External drive sync excludes macOS volume metadata matching bum2")
    func externalVolumeExclusionRules() {
        let engine = ExclusionRuleEngine()
        let rules = DriveSyncOrchestrator.externalVolumeExclusionRules

        #expect(engine.matchingPattern(relativePath: ".Trashes/501/file", isDirectory: false, rules: rules) != nil)
        #expect(engine.matchingPattern(relativePath: ".Spotlight-V100/Store", isDirectory: false, rules: rules) != nil)
        #expect(engine.matchingPattern(relativePath: ".fseventsd/0001", isDirectory: false, rules: rules) != nil)
        #expect(engine.matchingPattern(relativePath: ".TemporaryItems/tmp", isDirectory: false, rules: rules) != nil)
        #expect(engine.matchingPattern(relativePath: ".DocumentRevisions-V100/db", isDirectory: false, rules: rules) != nil)
        #expect(engine.matchingPattern(relativePath: "Movies/.DS_Store", isDirectory: false, rules: rules) != nil)
        #expect(engine.matchingPattern(relativePath: "Movies/Dune.mkv", isDirectory: false, rules: rules) == nil)
    }
}
