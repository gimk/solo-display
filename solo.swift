import Foundation
import CoreGraphics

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

func externalOnlineIDs() -> [CGDirectDisplayID] {
    onlineIDs().filter { CGDisplayIsBuiltin($0) == 0 }
}

// MARK: - State file

var statePath: String {
    "\(NSHomeDirectory())/Library/Application Support/solo-display/state.json"
}

func readState() -> [CGDirectDisplayID] {
    guard let data = FileManager.default.contents(atPath: statePath),
          let arr = try? JSONSerialization.jsonObject(with: data) as? [UInt32]
    else { return [] }
    return arr.map { CGDirectDisplayID($0) }
}

func writeState(_ ids: [CGDirectDisplayID]) -> Bool {
    let dir = (statePath as NSString).deletingLastPathComponent
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    } catch {
        return false
    }
    let merged = Array(Set(readState() + ids)).sorted()
    guard let data = try? JSONSerialization.data(withJSONObject: merged) else { return false }
    do {
        try data.write(to: URL(fileURLWithPath: statePath), options: .atomic)
        return true
    } catch {
        return false
    }
}

func clearState() {
    try? FileManager.default.removeItem(atPath: statePath)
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
    fputs("""
    usage: solo <command> [--dry-run]
      on       solo mode on: use only the built-in display
      off      solo mode off: reconnect external displays
      toggle   on if an external display is online, else off
      status   list displays (read-only)

    """, stderr)
    exit(2)
}

func cmdStatus() {
    let online = Set(onlineIDs())
    let combined = Array(Set(allIDs() + onlineIDs() + readState())).sorted()
    print("ID\tKind\tState\tMain")
    for id in combined {
        let b = CGDisplayIsBuiltin(id)
        let kind = b == 1 ? "built-in" : (b == 0 ? "external" : "unknown")
        let state = online.contains(id) ? "online" : "offline"
        let main = online.contains(id) && CGDisplayIsMain(id) != 0 ? "main" : "-"
        print("\(id)\t\(kind)\t\(state)\t\(main)")
    }
}

func cmdDisconnect(dryRun: Bool) -> Int32 {
    // Safety: a built-in display must be online, active, and awake.
    let safe = onlineIDs().contains {
        CGDisplayIsBuiltin($0) == 1 && CGDisplayIsActive($0) == 1 && CGDisplayIsAsleep($0) == 0
    }
    guard safe else {
        fputs("solo: no active built-in display; refusing to leave you with no screen\n", stderr)
        return 1
    }
    let targets = externalOnlineIDs()
    guard !targets.isEmpty else {
        print("No external display is connected.")
        return 0
    }
    if dryRun {
        print("dry-run: would disable external display(s): \(targets.map(String.init).joined(separator: ", "))")
        print("dry-run: would write state file: \(statePath)")
        return 0
    }
    guard writeState(targets) else {
        fputs("solo: cannot write state file \(statePath); aborting before any display is disabled\n", stderr)
        return 1
    }
    var anyFailed = false
    for id in targets {
        if !setEnabled(id, false) { anyFailed = true }
    }
    guard !anyFailed else { return 1 }
    guard waitFor(timeoutMs: 3000, condition: { externalOnlineIDs().isEmpty }) else {
        fputs("solo: external display is still online after disable\n", stderr)
        return 1
    }
    print("External display(s) disconnected.")
    return 0
}

func cmdReconnect(dryRun: Bool) -> Int32 {
    let online = Set(onlineIDs())
    // State file IDs are never filtered by CGDisplayIsBuiltin: a disabled display
    // can become an ID that CoreGraphics does not know (returns -1).
    let stateIDs = readState()
    let slsIDs = allIDs().filter { CGDisplayIsBuiltin($0) != 1 }
    let candidates = Array(Set(stateIDs + slsIDs))
        .filter { !online.contains($0) }
        .sorted()
    if candidates.isEmpty {
        if !externalOnlineIDs().isEmpty {
            print("The external display is already on.")
            return 0
        }
        fputs("solo: no disconnected display found\n", stderr)
        return 1
    }
    if dryRun {
        print("dry-run: would enable display(s): \(candidates.map(String.init).joined(separator: ", "))")
        print("dry-run: would clear state file: \(statePath)")
        return 0
    }
    // Try every candidate; one failure must not stop the others.
    for id in candidates {
        _ = setEnabled(id, true)
    }
    if waitFor(timeoutMs: 3000, condition: { !externalOnlineIDs().isEmpty }) {
        clearState()
        print("External display(s) reconnected.")
        return 0
    }
    fputs("solo: no external display came online\n", stderr)
    fputs("solo: recovery: unplug and replug the cable, or log out and log back in\n", stderr)
    return 1
}

// MARK: - Main

guard loadSkyLight() else { exit(1) }

let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else { usage() }

let cmd = args[0]
guard ["off", "on", "toggle", "status"].contains(cmd) else { usage() }

let dryRun: Bool
switch args.count {
case 1:
    dryRun = false
case 2:
    guard args[1] == "--dry-run" else { usage() }
    guard cmd != "status" else { usage() } // status takes no --dry-run
    dryRun = true
default:
    usage()
}

switch cmd {
case "status":
    cmdStatus(); exit(0)
case "on":
    exit(cmdDisconnect(dryRun: dryRun))
case "off":
    exit(cmdReconnect(dryRun: dryRun))
case "toggle":
    exit(externalOnlineIDs().isEmpty ? cmdReconnect(dryRun: dryRun) : cmdDisconnect(dryRun: dryRun))
default:
    usage()
}
