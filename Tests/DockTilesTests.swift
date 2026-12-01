import Foundation

@main
enum DockTilesTests {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        if condition { print("PASS \(name)") } else { failures += 1; print("FAIL \(name)") }
    }

    static func tile(_ id: String?, _ url: String) -> [String: Any] {
        var data: [String: Any] = ["file-data": ["_CFURLString": url, "_CFURLStringType": 15]]
        if let id { data["bundle-identifier"] = id }
        return ["GUID": Int.random(in: 1...999), "tile-type": "file-tile", "tile-data": data]
    }

    static func ids(_ items: [[String: Any]]?) -> [String] {
        (items ?? []).compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }
    }

    static func main() {
        let me = "com.kegfire.mvoice.debug.slotC"
        let myURL = URL(fileURLWithPath: "/Users/x/Library/Developer/mVoice Slots/C/mVoice C.app")
        let finder = tile("com.apple.finder", "file:///System/Library/CoreServices/Finder.app/")
        let xcode = tile("com.apple.dt.Xcode", "file:///Applications/Xcode.app/")
        let music = tile("com.apple.Music", "file:///System/Applications/Music.app/")
        let mine = tile(me, myURL.absoluteString)
        let dock = [finder, xcode, mine, music]

        check(DockTiles.find(in: dock, bundleID: me, bundleURL: myURL)?.index == 2, "finds the pinned tile and its position")
        check(ids(DockTiles.removing(from: dock, bundleID: me, bundleURL: myURL)) == ["com.apple.finder", "com.apple.dt.Xcode", "com.apple.Music"], "unpin keeps the others in order")
        check(DockTiles.removing(from: [finder, music], bundleID: me, bundleURL: myURL) == nil, "nothing to unpin: no Dock restart")
        check(DockTiles.find(in: [], bundleID: me, bundleURL: myURL) == nil, "empty Dock")

        // The main build and a slot are different apps.
        let mainBuild = tile("com.kegfire.mvoice.debug", "file:///Applications/mVoice.app/")
        check(DockTiles.removing(from: [mainBuild], bundleID: me, bundleURL: myURL) == nil, "another mVoice build stays pinned")

        // Entries without a bundle id match by path; spacers and malformed tiles never match.
        check(DockTiles.find(in: [finder, tile(nil, myURL.absoluteString)], bundleID: me, bundleURL: myURL)?.index == 1, "matches by path without bundle id")
        check(DockTiles.removing(from: [["tile-type": "spacer-tile"], ["tile-data": ["file-label": "x"]]], bundleID: me, bundleURL: myURL) == nil, "ignores spacers and malformed tiles")

        // Restore puts the tile back where it was.
        let unpinned = DockTiles.removing(from: dock, bundleID: me, bundleURL: myURL) ?? []
        check(ids(DockTiles.restoring(mine, at: 2, in: unpinned, bundleID: me, bundleURL: myURL)) == ids(dock), "restore returns to the old position")
        check(ids(DockTiles.restoring(mine, at: 9, in: [finder], bundleID: me, bundleURL: myURL)) == ["com.apple.finder", me], "restore past the end appends")
        check(DockTiles.restoring(mine, at: 0, in: dock, bundleID: me, bundleURL: myURL) == nil, "already pinned again: no duplicate")

        // Saved tile survives the property-list round trip used for UserDefaults, bookmark data included.
        var withBookmark = mine
        var data = withBookmark["tile-data"] as! [String: Any]
        data["book"] = Data([0x62, 0x6f, 0x6f, 0x6b])
        withBookmark["tile-data"] = data
        let saved: [String: Any] = ["index": 2, "tile": withBookmark]
        let encoded = try? PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
        let decoded = encoded.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let back = decoded?["tile"] as? [String: Any]
        check(decoded?["index"] as? Int == 2 && back.map { DockTiles.matches($0, bundleID: me, bundleURL: myURL) } == true
              && ((back?["tile-data"] as? [String: Any])?["book"] as? Data) == Data([0x62, 0x6f, 0x6f, 0x6b]), "saved tile round-trips")

        if failures > 0 { print("\(failures) failed"); exit(1) }
        print("All DockTiles tests passed")
    }
}
