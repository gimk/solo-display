import Foundation
import CoreGraphics
import AppKit

let version = "0.3.0"
let usageText = """
usage: solo on [display] [--dry-run]
       solo off [display] [--dry-run]
       solo toggle [display] [--dry-run]
       solo status [--json]
       solo --help
       solo --version
  on       solo mode on: disconnect all external displays, or only the selected one
  off      solo mode off: reconnect all external displays, or only the selected one
  toggle   on if an external display is online, else off; selection changes only that display
  status   list displays (read-only), as a table or as JSON with --json
  --help   show this help
  --version
           show the version

"""

// MARK: - SkyLight private API (loaded at run time)

typealias SLSConfigureDisplayEnabledFn = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> CGError
typealias SLSGetDisplayListFn = @convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError

private var slsConfigure: SLSConfigureDisplayEnabledFn?
private var slsGetList: SLSGetDisplayListFn?

func loadSkyLight() -> Bool {
    guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
        fputs("solo: cannot load SkyLight.framework\n", stderr); return false
    }
    guard let s1 = dlsym(h, "SLSConfigureDisplayEnabled") else {
        fputs("solo: symbol SLSConfigureDisplayEnabled not found; a macOS update may have broken solo\n", stderr); return false
    }
    guard let s2 = dlsym(h, "SLSGetDisplayList") else {
        fputs("solo: symbol SLSGetDisplayList not found; a macOS update may have broken solo\n", stderr); return false
    }
    slsConfigure = unsafeBitCast(s1, to: SLSConfigureDisplayEnabledFn.self)
    slsGetList = unsafeBitCast(s2, to: SLSGetDisplayListFn.self)
    return true
}

// MARK: - Display helpers

struct StateEntry: Equatable {
    let id: CGDirectDisplayID
    let name: String?
    let uuid: String?
}

struct Display {
    let id: CGDirectDisplayID
    let name: String
    let builtIn: Bool
    let online: Bool
    let uuid: String?
}

func displayUUID(_ id: CGDirectDisplayID) -> String? {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
          let string = CFUUIDCreateString(kCFAllocatorDefault, uuid)
    else { return nil }
    return (string as String).uppercased()
}

struct Snapshot {
    let online: Set<CGDirectDisplayID>
    let all: Set<CGDirectDisplayID>
    let state: [StateEntry]
    let names: [CGDirectDisplayID: String]
}

func onlineIDs() -> [CGDirectDisplayID] {
    var n: UInt32 = 0
    CGGetOnlineDisplayList(0, nil, &n)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    CGGetOnlineDisplayList(n, &ids, &n)
    return Array(ids.prefix(Int(n)))
}

func allIDs() -> [CGDirectDisplayID] {
    guard let fn = slsGetList else { return [] }
    var n: UInt32 = 0
    _ = fn(0, nil, &n)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    _ = fn(n, &ids, &n)
    return Array(ids.prefix(Int(n)))
}

func onlineDisplayNames() -> [CGDirectDisplayID: String] {
    var names: [CGDirectDisplayID: String] = [:]
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    for screen in NSScreen.screens {
        guard let number = screen.deviceDescription[key] as? NSNumber else { continue }
        names[CGDirectDisplayID(number.uint32Value)] = screen.localizedName
    }
    return names
}

func takeSnapshot() -> Snapshot {
    // Read AppKit only once. Display changes can invalidate NSScreen.screens.
    let names = onlineDisplayNames()
    let online = Set(onlineIDs())
    let all = Set(allIDs())
    let state = resolveState(readState(), all: all, online: online)
    return Snapshot(online: online, all: all, state: state, names: names)
}

func displayName(_ id: CGDirectDisplayID, snapshot: Snapshot) -> String {
    if let name = snapshot.names[id], !name.isEmpty { return name }
    if let name = snapshot.state.first(where: { $0.id == id })?.name, !name.isEmpty { return name }
    return "-"
}

func makeDisplay(_ id: CGDirectDisplayID, snapshot: Snapshot) -> Display {
    let online = snapshot.online.contains(id)
    let liveUUID = displayUUID(id)
    let savedUUID = snapshot.state.first(where: { $0.id == id })?.uuid
    return Display(
        id: id,
        name: displayName(id, snapshot: snapshot),
        builtIn: CGDisplayIsBuiltin(id) == 1,
        online: online,
        uuid: online ? liveUUID : (savedUUID ?? liveUUID)
    )
}

func allDisplays(snapshot: Snapshot) -> [Display] {
    let ids = Set(Array(snapshot.all) + Array(snapshot.online) + snapshot.state.map { $0.id })
    return ids.sorted().map { makeDisplay($0, snapshot: snapshot) }
}

func knownExternalDisplays(snapshot: Snapshot) -> [Display] {
    let onlineExternal = Array(snapshot.online).filter { CGDisplayIsBuiltin($0) == 0 }
    let slsExternal = Array(snapshot.all).filter { CGDisplayIsBuiltin($0) != 1 }
    let stateIDs = snapshot.state.map { $0.id }
    return Set(onlineExternal + slsExternal + stateIDs).sorted().map { makeDisplay($0, snapshot: snapshot) }
}

func formatDisplays(_ displays: [Display]) -> String {
    displays.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
}

// MARK: - State file

var statePath: String {
    "\(NSHomeDirectory())/Library/Application Support/solo-display/state.json"
}

func mergeState(_ newEntries: [StateEntry], into existing: [StateEntry]) -> [StateEntry] {
    var byID: [CGDirectDisplayID: StateEntry] = [:]
    for entry in existing + newEntries {
        if let old = byID[entry.id] {
            if let newUUID = entry.uuid, let oldUUID = old.uuid, newUUID != oldUUID {
                byID[entry.id] = entry
            } else {
                byID[entry.id] = StateEntry(
                    id: entry.id,
                    name: entry.name ?? old.name,
                    uuid: entry.uuid ?? old.uuid
                )
            }
        } else {
            byID[entry.id] = entry
        }
    }
    return byID.values.sorted { $0.id < $1.id }
}

func readState() -> [StateEntry] {
    guard let data = FileManager.default.contents(atPath: statePath),
          let json = try? JSONSerialization.jsonObject(with: data),
          let arr = json as? [Any]
    else { return [] }
    var entries: [StateEntry] = []
    for item in arr {
        if let number = item as? NSNumber {
            entries.append(StateEntry(id: CGDirectDisplayID(number.uint32Value), name: nil, uuid: nil))
            continue
        }
        guard let object = item as? [String: Any], let number = object["id"] as? NSNumber else { continue }
        var name: String?
        if let savedName = object["name"] as? String, !savedName.isEmpty, savedName != "-" {
            name = savedName
        }
        var uuid: String?
        if let savedUUID = object["uuid"] as? String {
            uuid = UUID(uuidString: savedUUID)?.uuidString
        }
        entries.append(StateEntry(id: CGDirectDisplayID(number.uint32Value), name: name, uuid: uuid))
    }
    return mergeState(entries, into: [])
}

func resolveState(_ entries: [StateEntry], all: Set<CGDirectDisplayID>, online: Set<CGDirectDisplayID>) -> [StateEntry] {
    let currentIDs = all.union(online)
    var resolved: [StateEntry] = []
    for entry in entries {
        guard let uuid = entry.uuid else {
            resolved.append(entry)
            continue
        }
        let matches = currentIDs.filter {
            displayUUID($0)?.caseInsensitiveCompare(uuid) == .orderedSame
        }
        if matches.contains(entry.id) {
            resolved.append(entry)
            continue
        }
        if matches.count == 1, let id = matches.first {
            resolved.append(StateEntry(id: id, name: entry.name, uuid: entry.uuid))
            continue
        }
        if online.contains(entry.id),
           let liveUUID = displayUUID(entry.id),
           liveUUID.caseInsensitiveCompare(uuid) != .orderedSame {
            continue
        }
        resolved.append(entry)
    }
    return mergeState(resolved, into: [])
}

func writeState(_ entries: [StateEntry]) -> Bool {
    if entries.isEmpty {
        guard FileManager.default.fileExists(atPath: statePath) else { return true }
        do {
            try FileManager.default.removeItem(atPath: statePath)
            return true
        } catch {
            return false
        }
    }
    let dir = (statePath as NSString).deletingLastPathComponent
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    } catch {
        return false
    }
    let objects: [[String: Any]] = entries.sorted { $0.id < $1.id }.map { entry in
        var object: [String: Any] = ["id": entry.id, "name": entry.name ?? "-"]
        if let uuid = entry.uuid { object["uuid"] = uuid }
        return object
    }
    guard let data = try? JSONSerialization.data(withJSONObject: objects) else { return false }
    do {
        try data.write(to: URL(fileURLWithPath: statePath), options: .atomic)
        return true
    } catch {
        return false
    }
}

func updateState(original: [StateEntry], removing ids: Set<CGDirectDisplayID>, dryRun: Bool) -> Bool {
    let updated = original.filter { !ids.contains($0.id) }
    if updated == original || dryRun { return true }
    return writeState(updated)
}

// MARK: - Display selection

func printDisplayList(_ displays: [Display], header: String) {
    fputs("\(header)\n", stderr)
    if displays.isEmpty { fputs("  (none)\n", stderr) }
    for display in displays {
        fputs("  \(display.id)\t\(display.name)\t\(display.uuid ?? "-")\n", stderr)
    }
}

func selectDisplay(_ argument: String, snapshot: Snapshot) -> Display? {
    let displays = allDisplays(snapshot: snapshot)
    let digits = argument.allSatisfy { $0 >= "0" && $0 <= "9" }
    var matches: [Display]
    if digits {
        if let id = CGDirectDisplayID(argument) {
            matches = displays.filter { $0.id == id }
        } else {
            matches = []
        }
    } else if UUID(uuidString: argument) != nil {
        matches = displays.filter {
            $0.uuid?.caseInsensitiveCompare(argument) == .orderedSame
        }
    } else {
        let exact = displays.filter { $0.name.caseInsensitiveCompare(argument) == .orderedSame }
        matches = exact.isEmpty ? displays.filter {
            $0.name.range(of: argument, options: .caseInsensitive) != nil
        } : exact
    }
    let external = matches.filter { !$0.builtIn }
    if external.isEmpty && !matches.isEmpty {
        fputs("solo: the built-in display cannot be selected\n", stderr)
        return nil
    }
    matches = external
    if matches.isEmpty {
        fputs("solo: no display matches '\(argument)'\n", stderr)
        printDisplayList(knownExternalDisplays(snapshot: snapshot), header: "known external displays:")
        return nil
    }
    if matches.count > 1 {
        fputs("solo: more than one display matches '\(argument)'; use the ID or UUID\n", stderr)
        printDisplayList(matches, header: "matches:")
        return nil
    }
    return matches[0]
}

// MARK: - Display configuration (one transaction per display, .forSession only)

func setEnabled(_ id: CGDirectDisplayID, _ enabled: Bool) -> Bool {
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
        fputs("solo: CGBeginDisplayConfiguration failed\n", stderr); return false
    }
    let err = slsConfigure!(cfg, id, enabled)
    guard err == .success else {
        fputs("solo: SLSConfigureDisplayEnabled(\(id), \(enabled)) error \(err.rawValue)\n", stderr)
        CGCancelDisplayConfiguration(cfg)
        return false
    }
    let done = CGCompleteDisplayConfiguration(cfg, .forSession)
    guard done == .success else {
        fputs("solo: CGCompleteDisplayConfiguration(\(id)) error \(done.rawValue)\n", stderr)
        return false
    }
    return true
}

// MARK: - Polling helper

func waitFor(timeoutMs: Int, condition: () -> Bool) -> Bool {
    var elapsed = 0
    while elapsed < timeoutMs {
        if condition() { return true }
        usleep(100_000) // 100 ms
        elapsed += 100
    }
    return condition()
}

// MARK: - Commands

func usage() -> Never {
    fputs(usageText, stderr)
    exit(2)
}

func displayKind(_ display: Display) -> String {
    display.builtIn ? "built-in" : (CGDisplayIsBuiltin(display.id) == 0 ? "external" : "unknown")
}

func displayIsMain(_ display: Display) -> Bool {
    display.online && CGDisplayIsMain(display.id) != 0
}

func cmdStatus(snapshot: Snapshot, json: Bool) {
    let displays = allDisplays(snapshot: snapshot)
    if json {
        let objects: [[String: Any]] = displays.map { display in
            var object: [String: Any] = [
                "id": display.id,
                "kind": displayKind(display),
                "online": display.online,
                "main": displayIsMain(display)
            ]
            if let uuid = display.uuid {
                object["uuid"] = uuid
            } else {
                object["uuid"] = NSNull()
            }
            if display.name == "-" {
                object["name"] = NSNull()
            } else {
                object["name"] = display.name
            }
            return object
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: objects,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            fputs("solo: cannot encode status as JSON\n", stderr)
            exit(1)
        }
        print(String(decoding: data, as: UTF8.self))
        return
    }
    print("ID\tKind\tState\tMain\tName\tUUID")
    for display in displays {
        let state = display.online ? "online" : "offline"
        let main = displayIsMain(display) ? "main" : "-"
        print("\(display.id)\t\(displayKind(display))\t\(state)\t\(main)\t\(display.name)\t\(display.uuid ?? "-")")
    }
}

func cmdDisconnect(selected: Display?, dryRun: Bool, snapshot: Snapshot) -> Int32 {
    // Safety: a built-in display must be online, active, and awake.
    let online = Set(onlineIDs())
    let safe = online.contains {
        CGDisplayIsBuiltin($0) == 1 && CGDisplayIsActive($0) == 1 && CGDisplayIsAsleep($0) == 0
    }
    guard safe else {
        fputs("solo: no active built-in display; refusing to leave you with no screen\n", stderr)
        return 1
    }
    let targets: [Display]
    if let selected = selected {
        if !online.contains(selected.id) {
            print("\(selected.name) (\(selected.id)) is already disconnected.")
            return 0
        }
        guard CGDisplayIsBuiltin(selected.id) != 1 else {
            fputs("solo: the built-in display cannot be selected\n", stderr)
            return 1
        }
        targets = [Display(
            id: selected.id,
            name: displayName(selected.id, snapshot: snapshot),
            builtIn: false,
            online: true,
            uuid: selected.uuid
        )]
    } else {
        targets = Array(online).filter { CGDisplayIsBuiltin($0) == 0 }.sorted().map {
            makeDisplay($0, snapshot: snapshot)
        }
    }
    guard !targets.isEmpty else {
        print("No external display is connected.")
        return 0
    }
    if dryRun {
        print("dry-run: would disable display(s): \(formatDisplays(targets))")
        print("dry-run: would write state file: \(statePath)")
        return 0
    }
    let entries = targets.map {
        StateEntry(id: $0.id, name: $0.name == "-" ? nil : $0.name, uuid: $0.uuid)
    }
    guard writeState(mergeState(entries, into: snapshot.state)) else {
        fputs("solo: cannot write state file \(statePath); aborting before any display is disabled\n", stderr)
        return 1
    }
    var anyFailed = false
    for id in targets.map({ $0.id }) {
        if !setEnabled(id, false) { anyFailed = true }
    }
    _ = waitFor(timeoutMs: 3000, condition: {
        let current = Set(onlineIDs())
        return targets.allSatisfy { !current.contains($0.id) }
    })
    let finalOnline = Set(onlineIDs())
    let stillOnline = targets.filter { finalOnline.contains($0.id) }
    if !stillOnline.isEmpty {
        for display in stillOnline {
            fputs("solo: \(display.name) (\(display.id)) is still online after disable\n", stderr)
        }
        return 1
    }
    guard !anyFailed else { return 1 }
    print("Disconnected: \(formatDisplays(targets))")
    return 0
}

func cmdReconnect(selected: Display?, dryRun: Bool, snapshot: Snapshot) -> Int32 {
    let online = snapshot.online
    let state = snapshot.state
    let candidates: [Display]
    if let selected = selected {
        if online.contains(selected.id) {
            guard updateState(original: state, removing: online, dryRun: dryRun) else {
                fputs("solo: cannot write state file \(statePath)\n", stderr)
                return 1
            }
            print("\(selected.name) (\(selected.id)) is already online.")
            return 0
        }
        candidates = [Display(
            id: selected.id,
            name: displayName(selected.id, snapshot: snapshot),
            builtIn: false,
            online: false,
            uuid: selected.uuid
        )]
    } else {
        // State file IDs are never filtered by CGDisplayIsBuiltin: a disabled display
        // can become an ID that CoreGraphics does not know (returns -1).
        let stateIDs = state.map { $0.id }
        let slsIDs = Array(snapshot.all).filter { CGDisplayIsBuiltin($0) != 1 }
        candidates = Array(Set(stateIDs + slsIDs)).filter { !online.contains($0) }.sorted().map {
            makeDisplay($0, snapshot: snapshot)
        }
    }
    if candidates.isEmpty {
        guard updateState(original: state, removing: online, dryRun: dryRun) else {
            fputs("solo: cannot write state file \(statePath)\n", stderr)
            return 1
        }
        if online.contains(where: { CGDisplayIsBuiltin($0) == 0 }) {
            print("The external display is already on.")
            return 0
        }
        fputs("solo: no disconnected display found\n", stderr)
        return 1
    }
    if dryRun {
        print("dry-run: would enable display(s): \(formatDisplays(candidates))")
        print("dry-run: would update state file: \(statePath)")
        return 0
    }
    // Try every candidate; one failure must not stop the others.
    for display in candidates {
        _ = setEnabled(display.id, true)
    }
    _ = waitFor(timeoutMs: 3000, condition: {
        let current = Set(onlineIDs())
        return candidates.allSatisfy { current.contains($0.id) }
    })
    let finalOnline = Set(onlineIDs())
    let finalAll = Set(allIDs())
    let reconnected = candidates.filter { finalOnline.contains($0.id) }
    let offline = candidates.filter { !finalOnline.contains($0.id) }
    let stillListed = offline.filter { finalAll.contains($0.id) }
    let unplugged = offline.filter { !finalAll.contains($0.id) }
    let anotherExternalOnline = finalOnline.contains { CGDisplayIsBuiltin($0) == 0 }
    let removeUnplugged = !unplugged.isEmpty && (!reconnected.isEmpty || anotherExternalOnline)
    var removedIDs = finalOnline
    if removeUnplugged { removedIDs.formUnion(unplugged.map { $0.id }) }
    guard updateState(original: state, removing: removedIDs, dryRun: false) else {
        fputs("solo: cannot write state file \(statePath)\n", stderr)
        return 1
    }
    if !reconnected.isEmpty {
        print("Reconnected: \(formatDisplays(reconnected))")
    }
    if removeUnplugged {
        print("No longer connected: \(formatDisplays(unplugged))")
    }
    var failed = false
    for display in stillListed {
        fputs("solo: \(display.name) (\(display.id)) is still offline after enable\n", stderr)
        failed = true
    }
    if !removeUnplugged {
        for display in unplugged {
            fputs("solo: \(display.name) (\(display.id)) did not come online and is no longer listed\n", stderr)
            failed = true
        }
    }
    if failed {
        fputs("solo: recovery: unplug and replug the cable, or log out and log back in\n", stderr)
        return 1
    }
    return 0
}

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") {
    fputs(usageText, stdout)
    exit(0)
}
if args.count == 1 && (args[0] == "--version" || args[0] == "-v") {
    print(version)
    exit(0)
}
guard !args.isEmpty else { usage() }

let cmd = args[0]
guard ["off", "on", "toggle", "status"].contains(cmd) else { usage() }

var dryRun = false
var statusJSON = false
var displayArgument: String?
if cmd == "status" {
    guard args.count <= 2 else { usage() }
    if args.count == 2 {
        guard args[1] == "--json" else { usage() }
        statusJSON = true
    }
} else {
    var rest = Array(args.dropFirst())
    if let last = rest.last, last == "--dry-run" {
        dryRun = true
        rest.removeLast()
    }
    guard rest.count <= 1 else { usage() }
    if let display = rest.first {
        guard !display.isEmpty, !display.hasPrefix("-") else { usage() }
        displayArgument = display
    }
}

guard loadSkyLight() else { exit(1) }
let snapshot = takeSnapshot()

var selected: Display?
if let argument = displayArgument {
    guard let display = selectDisplay(argument, snapshot: snapshot) else { exit(1) }
    selected = display
}

switch cmd {
case "status":
    cmdStatus(snapshot: snapshot, json: statusJSON); exit(0)
case "on":
    exit(cmdDisconnect(selected: selected, dryRun: dryRun, snapshot: snapshot))
case "off":
    exit(cmdReconnect(selected: selected, dryRun: dryRun, snapshot: snapshot))
case "toggle":
    if let selected = selected {
        if selected.online {
            exit(cmdDisconnect(selected: selected, dryRun: dryRun, snapshot: snapshot))
        } else {
            exit(cmdReconnect(selected: selected, dryRun: dryRun, snapshot: snapshot))
        }
    }
    if snapshot.online.contains(where: { CGDisplayIsBuiltin($0) == 0 }) {
        exit(cmdDisconnect(selected: nil, dryRun: dryRun, snapshot: snapshot))
    } else {
        exit(cmdReconnect(selected: nil, dryRun: dryRun, snapshot: snapshot))
    }
default:
    usage()
}
