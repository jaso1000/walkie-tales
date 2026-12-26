import AVFoundation
import UIKit

/// The remote-control API (same endpoints and JSON as the Android player, so the companion page works as is).
extension PlayerViewController {

    /// The song's own tags, for the remote's "Find names": title, album, artist and track number.
    static func addTags(_ o: inout [String: Any], _ u: URL) {
        if let k = Store.audioKind(u) { o["kind"] = k } // what the file really is
        let asset = AVURLAsset(url: Store.playableURL(u))
        func text(_ key: AVMetadataKey) -> String? {
            AVMetadataItem.metadataItems(from: asset.commonMetadata, withKey: key, keySpace: .common).first?.stringValue?
                .trimmingCharacters(in: .whitespaces)
        }
        if let t = text(.commonKeyTitle), !t.isEmpty { o["title"] = t }
        if let a = text(.commonKeyAlbumName), !a.isEmpty { o["album"] = a }
        if let a = text(.commonKeyArtist), !a.isEmpty { o["artist"] = a }
        let ids: [AVMetadataIdentifier] = [.id3MetadataTrackNumber, .iTunesMetadataTrackNumber]
        for id in ids {
            guard let item = AVMetadataItem.metadataItems(from: asset.metadata, filteredByIdentifier: id).first else { continue }
            if let s = item.stringValue, let n = Int(s.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") { o["track"] = n; break }
            if let d = item.dataValue, d.count >= 4 { o["track"] = Int(d[2]) << 8 | Int(d[3]); break } // iTunes "trkn": 0,0,n,n,total…
        }
    }

    func remote(_ r: RemoteServer.Request, _ b: [String: Any]) throws -> [String: Any]? {
        let post = r.method == "POST"
        switch r.path {
        case "/api/status": return statusJson()
        case "/api/library": return library()
        case "/api/cards": return ["cards": [], "linking": NSNull()]
        case "/api/folder": // the files in one folder, for the remote's song list and "skip what's already there"
            let f = r.query["name"] ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f) else { throw RemoteError("No folder called \(f)") }
            let items = (try? FileManager.default.contentsOfDirectory(at: Store.dir(f), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            let tags = r.query["tags"] == "1"
            var read = 0
            let files: [[String: Any]] = items
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { Store.natLess($0.lastPathComponent, $1.lastPathComponent) }
                .map { u in
                    var o: [String: Any] = ["name": u.lastPathComponent, "size": (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0]
                    if tags && read < 200 && (Store.audioExt.contains(u.pathExtension.lowercased()) || ["ogg", "oga", "opus"].contains(u.pathExtension.lowercased())) { read += 1; Self.addTags(&o, u) }
                    return o
                }
            return ["name": f, "files": files]
        case "/api/settings":
            if post {
                Store.applySettings(b)
                // the iPhone's own screen brightness (5–100 %), the same as Settings → Screen → Brightness
                if let n = (b["brightness"] as? NSNumber)?.doubleValue ?? Double("\(b["brightness"] ?? "")") {
                    let v = CGFloat(max(5, min(100, n))) / 100
                    if dimmed { savedBrightness = v } else { UIScreen.main.brightness = v } // dimmed: used when it wakes
                }
                applySettings()
            }
            var s = Store.settingsJson()
            s["brightness"] = Int(((dimmed ? savedBrightness : UIScreen.main.brightness) * 100 / 5).rounded()) * 5
            return ["settings": s]
        default: break
        }
        guard post else { return nil }
        if !screenLocked { wake() }
        switch r.path {
        case "/api/play":
            let f = b["folder"] as? String ?? ""
            guard f == Store.ALL || (Store.safeName(f) != nil && Store.folders().contains(f)) else { throw RemoteError("No folder called \(f)") }
            p.open(f, play: true)
        case "/api/toggle": p.toggle()
        case "/api/pause": p.pause()
        case "/api/resume": if !p.isPlaying { p.toggle() }
        case "/api/next": p.next()
        case "/api/prev": p.prev()
        case "/api/restart": p.restart()
        case "/api/stop": p.stop()
        case "/api/track":
            let i = (b["index"] as? NSNumber)?.intValue ?? -1
            guard p.tracks.indices.contains(i) else { throw RemoteError("No such track") }
            p.start(i, play: true)
        case "/api/seek":
            p.seek(((b["ms"] as? NSNumber)?.doubleValue ?? 0) / 1000)
        case "/api/volume":
            if let l = (b["level"] as? NSNumber)?.intValue { Volume.shared.set(level: l) }
            else { _ = Volume.shared.change((b["delta"] as? NSNumber)?.intValue ?? 0) }
            renderVolume()
        case "/api/sleep":
            p.setSleep(minutes: (b["minutes"] as? NSNumber)?.intValue ?? 0)
        case "/api/find": // "Ring the player" on the remote's Playing tab
            if (b["on"] as? Bool) ?? true { Finder.shared.start(self) } else { Finder.shared.stop() }
        case "/api/screen":
            setScreenLocked((b["off"] as? Bool) ?? !screenLocked)
        case "/api/message":
            let t = String((b["text"] as? String ?? "").trimmingCharacters(in: .whitespaces).prefix(120))
            if !t.isEmpty { flash(t, 20) }
        case "/api/covers/find":
            findCovers(force: (b["force"] as? Bool) ?? true)
            return ["started": true]
        case "/api/covers/remove":
            guard let f = Store.safeName(b["folder"] as? String) else { throw RemoteError("Bad folder") }
            ArtFinder.reject(f)
            if p.folder == f { applyTheme(); lastIndex = -1; updateUi() }
        case "/api/folder/delete": // remote → Library → "Delete": remove a folder and everything in it
            let f = b["folder"] as? String ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f) else { throw RemoteError("No folder called \(f)") }
            if p.folder == f { p.stop() }
            do { try FileManager.default.removeItem(at: Store.dir(f)) } catch { throw RemoteError("Couldn't delete \(f)") }
            Store.setCategory(f, nil)
            Store.setFavourite(f, false)
            flash("Deleted “\(f)”", 3)
            libraryChanged()
        case "/api/folder/rename": // remote → "Find names": give the folder the real album or book name
            let f = b["folder"] as? String ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f) else { throw RemoteError("No folder called \(f)") }
            guard let to = Store.safeName((b["to"] as? String)?.trimmingCharacters(in: .whitespaces)) else { throw RemoteError("Bad folder name") }
            if to != f {
                let fm = FileManager.default
                if fm.fileExists(atPath: Store.dir(to).path) && to.lowercased() != f.lowercased() { throw RemoteError("There's already a folder called \(to)") }
                if p.folder == f { p.stop() }
                do {
                    if to.lowercased() == f.lowercased() { // only the capitals change: go via a temporary name
                        let tmp = Store.dir(".rename-\(Int(Date().timeIntervalSince1970))")
                        try fm.moveItem(at: Store.dir(f), to: tmp); try fm.moveItem(at: tmp, to: Store.dir(to))
                    } else { try fm.moveItem(at: Store.dir(f), to: Store.dir(to)) }
                } catch { throw RemoteError("Couldn't rename \(f)") }
                for k in ["art:", "autocat:", "cat:", "fav:", "pos:", "shuffle:", "repeat:", "resume:"] {
                    if let v = Store.ud.object(forKey: k + f) { Store.ud.set(v, forKey: k + to); Store.ud.removeObject(forKey: k + f) }
                }
                if Store.ud.string(forKey: "last") == f { Store.set("last", to) }
                flash("Renamed to “\(to)”", 3)
                libraryChanged()
            }
        case "/api/history/clear": // remote → Settings → Music time: forget what was played, and every saved place
            p.stop() // first: stopping saves the place
            Store.clearHistory()
            flash("Listen history cleared", 3)
            (presentedViewController as? LibraryViewController)?.reload()
        case "/api/limit": // remote: {add: minutes} for today, or {off: true} for no limit today
            if (b["off"] as? Bool) == true { Limit.offToday() } else { Limit.add(max(0, min(600, (b["add"] as? NSNumber)?.intValue ?? 30))) }
            flash("More music time today ★", 4)
        case "/api/folder/favourite": // remote → folder menu → Favourite
            let f = b["folder"] as? String ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f) else { throw RemoteError("No folder called \(f)") }
            Store.setFavourite(f, (b["on"] as? Bool) ?? true)
            (presentedViewController as? LibraryViewController)?.reload()
        case "/api/folder/category": // remote → folder menu → Type: auto, music, podcast, audiobook or radio
            let f = b["folder"] as? String ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f) else { throw RemoteError("No folder called \(f)") }
            let c = b["category"] as? String ?? "auto"
            if c == "auto" { Store.setCategory(f, nil) }
            else if Store.categories.contains(c) { Store.setCategory(f, c) }
            else { throw RemoteError("Unknown category \(c)") }
            (presentedViewController as? LibraryViewController)?.reload()
        case "/api/file/rename": // remote → song list → rename, or "Tidy names"
            let f = b["folder"] as? String ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f),
                  let from = Store.safeName(b["from"] as? String), let to = Store.safeName(b["to"] as? String) else { throw RemoteError("Bad folder or file name") }
            let src = Store.dir(f).appendingPathComponent(from), dst = Store.dir(f).appendingPathComponent(to)
            guard FileManager.default.fileExists(atPath: src.path) else { throw RemoteError("No file called \(from)") }
            if from != to {
                if FileManager.default.fileExists(atPath: dst.path) && from.lowercased() != to.lowercased() { throw RemoteError("There's already a file called \(to)") }
                do { try FileManager.default.moveItem(at: src, to: dst) } catch { throw RemoteError("Couldn't rename \(from)") }
                p.fileChanged(from: src, to: dst)
                lastIndex = -1; updateUi(); libraryChanged()
            }
        case "/api/file/delete":
            let f = b["folder"] as? String ?? ""
            guard Store.safeName(f) != nil, Store.folders().contains(f), let name = Store.safeName(b["name"] as? String) else { throw RemoteError("Bad folder or file name") }
            let u = Store.dir(f).appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: u.path) else { throw RemoteError("No file called \(name)") }
            do { try FileManager.default.removeItem(at: u) } catch { throw RemoteError("Couldn't delete \(name)") }
            p.fileChanged(from: u, to: nil)
            libraryChanged()
        case "/api/station":
            let name = String((b["name"] as? String ?? "").trimmingCharacters(in: .whitespaces).prefix(60))
            let url = (b["url"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let fold = (b["folder"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw RemoteError("Give the station a name") }
            guard Store.isUrl(url), url.count <= 1000 else { throw RemoteError("The stream address must start with http:// or https://") }
            guard let dir = Store.safeName(fold.isEmpty ? name.replacingOccurrences(of: "/", with: "") : fold) else { throw RemoteError("Bad folder name") }
            try Store.addStation(folder: dir, name: name, url: url)
            findCovers(force: false)
            flash("New radio station: \(name)", 4)
            (presentedViewController as? LibraryViewController)?.reload()
        case "/api/ui": // used by the automated simulator test to open screens for screenshots
            if let bat = b["battery"] as? String { BatteryView.testOverride = bat; batteryChanged(); return statusJson() }
            let show = b["show"] as? String ?? ""
            presentedViewController?.dismiss(animated: false)
            switch show {
            case "library": openLibrary()
            case "tracks": openTracks()
            case let s where s.hasPrefix("settings"): // "settings", or "settings-sound" etc. for one page
                let menu = SettingsViewController(page: nil)
                menu.owner = self
                let nav = UINavigationController(rootViewController: menu)
                nav.modalPresentationStyle = .fullScreen
                present(nav, animated: false)
                if s.hasPrefix("settings-") {
                    let pg = SettingsViewController(page: String(s.dropFirst(9)))
                    pg.owner = self
                    nav.pushViewController(pg, animated: false)
                }
            default: break
            }
        case "/api/cards/link", "/api/cards/cancel", "/api/cards/unlink":
            throw RemoteError("Cards aren't available on the iPhone player yet")
        default: return nil
        }
        return statusJson()
    }

    static let machine: String = {
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }()

    func statusJson() -> [String: Any] {
        var s: [String: Any] = [:]
        s["version"] = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " (iOS)"
        if let v = try? Store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { s["freeBytes"] = c } // for the remote's all-players page
        s["name"] = Store.string("kid_name")
        s["maker"] = "Apple" // the remote turns the hardware id (iPhone9,3) into "iPhone 7"
        s["model"] = Self.machine
        s["os"] = "iOS " + UIDevice.current.systemVersion
        s["bluetooth"] = HeadphonesButton.bluetooth
        s["headphones"] = HeadphonesButton.output() ?? NSNull()
        s["finding"] = Finder.shared.ringing
        let have = p.folder != nil && !p.tracks.isEmpty
        s["folder"] = have ? p.folder! : NSNull()
        s["title"] = have ? Store.label(p.folder!) : NSNull()
        s["playing"] = p.isPlaying
        if have, let t = p.current {
            s["track"] = t.name
            s["trackIndex"] = p.index
            s["trackCount"] = p.tracks.count
            s["tracks"] = p.tracks.map { $0.name }
        }
        s["live"] = p.isLive
        s["connecting"] = p.connecting
        if p.player != nil && !p.isLive {
            s["position"] = Int(p.position * 1000)
            s["duration"] = Int(p.duration * 1000)
        }
        let v = Volume.shared
        s["volume"] = ["level": v.level, "cap": v.capSteps, "max": v.steps, "quiet": v.quietNow]
        s["sleepMinutesLeft"] = p.sleepAt.map { Int(($0.timeIntervalSinceNow + 59) / 60) } ?? 0
        let d = UIDevice.current
        s["battery"] = d.batteryLevel < 0 ? -1 : Int((d.batteryLevel * 100).rounded())
        s["charging"] = d.batteryState == .charging || d.batteryState == .full
        s["linking"] = NSNull()
        s["accent"] = Art.hex(accent)
        s["message"] = status.text ?? ""
        s["locked"] = UIAccessibility.isGuidedAccessEnabled
        s["nfc"] = "not on iPhone yet"
        s["screenOff"] = screenLocked
        s["canClearHistory"] = true // the remote shows "Clear listen history" (1.63+)
        s["listenedToday"] = Int(Limit.listenedMs / 60_000)
        s["allowedToday"] = Limit.allowedToday ?? -1
        s["limitReached"] = Limit.reached(p.folder)
        s["night"] = Bedtime.nightMode // 0 off, 1 orange night light, 2 green "OK to wake"
        s["bedtime"] = Bedtime.now
        s["dark"] = !blackout.isHidden
        return s
    }

    func library() -> [String: Any] {
        Self.library(nowPlaying: p.isPlaying ? p.folder : nil)
    }

    /// Reads every folder, which takes a while after a restart: the remote server calls this off the main thread
    /// (nowPlaying is taken on the main thread first).
    static func library(nowPlaying: String?) -> [String: Any] {
        var arr: [[String: Any]] = []
        for f in Store.folders() {
            let tracks = Store.listTracks(f)
            let cat = Store.category(f)
            arr.append([
                "name": f, "tracks": tracks.count, "live": !tracks.isEmpty && tracks.allSatisfy { $0.live }, "autoCover": Art.hasAuto(f), "cards": 0,
                "coverStamp": Int64(Store.stamp(f) * 1000), // the remote keeps covers until the folder changes
                "info": LibraryViewController.info(f, tracks: tracks, cat: cat, nowPlaying: nowPlaying), "color": Art.hex(Art.colorFor(f)),
                "progress": LibraryViewController.progress(f, cat: cat, count: tracks.count), "played": Store.ud.double(forKey: "played:" + f) * 1000,
                "shuffle": Store.flag("shuffle", f, false), "repeat": Store.flag("repeat", f, false),
                "category": cat, "autoCategory": Store.autoCategory(f),
                "favourite": Store.isFavourite(f),
            ])
        }
        var free: Int64 = 0
        if let v = try? Store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { free = c }
        return ["folders": arr, "actions": [] as [Any], "freeBytes": free]
    }
}
