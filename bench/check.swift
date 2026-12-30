// App model checks, run by bench/check.sh against an empty volume.
import Foundation
import SwiftUI

let volume = URL(fileURLWithPath: CommandLine.arguments[1])
let model = AppModel()
let files = FileManager.default

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL \(what)"); exit(1) }
}
func settle() async {
    while model.isScanning || model.isReadingTree { try? await Task.sleep(for: .milliseconds(20)) }
}
func child(_ name: String) -> FileNode { model.root!.children.first { $0.name == name }! }

for dir in ["a", "b"] {
    try files.createDirectory(at: volume.appending(path: dir), withIntermediateDirectories: true)
}
try Data(repeating: 1, count: 4 << 20).write(to: volume.appending(path: "a/shared"))
try files.copyItem(at: volume.appending(path: "a/shared"), to: volume.appending(path: "b/clone"))
try Data(repeating: 2, count: 8 << 20).write(to: volume.appending(path: "big"))

// Reserved space: the parts never go negative and always fill the disk.
let space = DiskSpace(capacity: 100, used: 60)
for (scanned, found, rest): (Int64, Int64, Int64) in [(0, 0, 60), (25, 25, 35), (60, 60, 0), (75, 60, 0), (-1, 0, 60)] {
    check(space.found(scanned) == found && space.remainder(found: scanned) == rest, "disk parts at \(scanned)")
    check(space.found(scanned) + space.remainder(found: scanned) + space.free == space.capacity, "disk sum at \(scanned)")
}
check(DiskSpace(capacity: 100, used: 150).free == 0 && DiskSpace(capacity: 100, used: -5).used == 0, "disk clamp")
let none = DiskSpace(capacity: 0, used: 0)
check(none.free == 0 && none.found(5) == 0 && none.remainder(found: 5) == 0, "empty disk")

// Cancelled scan: a partial tree has no "not in scan". Rescanning its root
// completes it, and then it does.
model.scan(dropped: volume)
model.cancelScan()
check(model.notInScan == nil, "remainder after a cancelled scan")
model.rescan(model.root!)
await settle()
let missing = model.disk!.remainder(found: model.root!.size)
check(missing > 0 && model.notInScan == missing, "remainder after completing a cancelled scan")
check(model.reserved(for: model.root!).first?.size == missing, "chart lost the remainder")

model.scan(dropped: volume)
await settle()
let total = model.root!.size, gap = model.notInScan
check(gap != nil, "no remainder on a whole disk")

// A folder rescan doesn't charge shared data again, and the tree can't be
// mutated while it is being read.
for name in ["a", "b", "a"] {
    model.rescan(child(name))
    model.toggleMark(child("big"))
    model.cleanMarked()
    check(files.fileExists(atPath: volume.appending(path: "big").path), "trashed during tree read")
    model.clearMarks()
    await settle()
    check(model.root!.size == total, "total changed by rescanning \(name)")
}

// Trashing leaves the remainder alone, also after rescanning another folder and
// after the Trash is emptied.
let before = model.notInScan
model.toggleMark(child("big"))
model.cleanMarked()
check(model.lastError == nil, model.lastError ?? "")
check(model.root!.size == total - 8 << 20, "size after trashing")
for emptied in [false, true] {
    if emptied {
        let trash = volume.appending(path: ".Trashes/\(getuid())")
        for name in try files.contentsOfDirectory(atPath: trash.path) {
            try files.removeItem(at: trash.appending(path: name))
        }
    }
    model.rescan(child("a"))
    await settle()
    check(model.notInScan == before, "remainder moved by a rescan, Trash emptied: \(emptied)")
}

// Empty the volume, then fill it for the folder rescan cases.
func reset(_ dirs: [String]) throws {
    for name in try files.contentsOfDirectory(atPath: volume.path) where !name.hasPrefix(".") {
        try files.removeItem(at: volume.appending(path: name))
    }
    for dir in dirs {
        try files.createDirectory(at: volume.appending(path: dir), withIntermediateDirectories: true)
    }
}
func write(_ path: String, mib: Int) throws {
    try Data(repeating: 7, count: mib << 20).write(to: volume.appending(path: path))
}
func fullScan() async -> Int64 {
    model.scan(dropped: volume)
    await settle()
    return model.root!.size
}
func rescan(_ name: String) async -> Int64 {
    model.rescan(child(name))
    await settle()
    return model.root!.size
}

// A hardlinked file that grew is still the same file: rescanning the folder
// that shows 0 must not charge it again.
try reset(["a", "b"])
try write("a/file", mib: 10)
try files.linkItem(at: volume.appending(path: "a/file"), to: volume.appending(path: "b/link"))
let linked = await fullScan()
let zeroed = child("a").size == 0 ? "a" : "b", charged = zeroed == "a" ? "b" : "a"
let handle = try FileHandle(forWritingTo: volume.appending(path: "a/file"))
try handle.seekToEnd()
try handle.write(contentsOf: Data(repeating: 8, count: 2 << 20))
try handle.close()
check(await rescan(zeroed) == linked, "grown hardlink charged twice")
let now = linked + 2 << 20
_ = await rescan(charged)
check(await rescan(zeroed) == now, "folder rescans differ from the files")
check(await fullScan() == now, "full scan of the grown hardlink")

// Clones of different sizes: rescanning either folder matches the full scan.
try reset(["a", "b"])
try write("a/file", mib: 10)
try files.copyItem(at: volume.appending(path: "a/file"), to: volume.appending(path: "b/clone"))
let fork = [UInt8](repeating: 9, count: 8 << 20)
check(setxattr(volume.appending(path: "b/clone").path, "com.apple.ResourceFork",
               fork, fork.count, 0, 0) == 0, "resource fork")
let grown = await fullScan()
check(grown >= 28 << 20, "grown clone undercounted")
for name in ["a", "b", "a"] {
    check(await rescan(name) == grown, "rescanning \(name) differs from the full scan")
}

// Trashing a parent of the folder being rescanned, after the read phase.
try reset(["outer/inner"])
for i in 0..<20_000 {
    files.createFile(atPath: volume.appending(path: "outer/inner/\(i)").path, contents: nil)
}
_ = await fullScan()
model.rescan(child("outer").children[0])
while model.isReadingTree { await Task.yield() }
check(model.isScanning, "rescan finished before the trash attempt")
model.toggleMark(child("outer"))
model.cleanMarked()
check(files.fileExists(atPath: volume.appending(path: "outer").path), "trashed during folder rescan")
model.clearMarks()
await settle()
model.toggleMark(child("outer"))          // and afterwards it works again
model.cleanMarked()
check(!files.fileExists(atPath: volume.appending(path: "outer").path),
      model.lastError ?? "trash still blocked after the rescan")

// Marks, selection and drill-down made while a folder is being rescanned point
// at nodes the rescan replaces. They're dropped, for deep items and direct ones.
try reset(["p/x/y"])
try write("p/x/y/f", mib: 1)
try write("p/g", mib: 2)
let marking = await fullScan()
// By name from the root each time: holding old nodes here would hide a crash.
func node(_ names: String...) -> FileNode {
    names.reduce(model.root!) { dir, name in dir.children.first { $0.name == name }! }
}
for names in [["p", "x", "y", "f"], ["p", "g"]] {
    model.rescan(node("p"))
    model.drill(into: node("p"))
    // Drilling deeper keeps the old nodes alive, which would hide the crash.
    if names.count == 2 { model.drill(into: node("p", "x")) }
    model.selected = names.count == 2 ? node("p", "g") : node("p", "x", "y", "f")
    model.toggleMark(model.selected!)
    await settle()
    model.cleanMarked()
    let file = names.joined(separator: "/")
    check(files.fileExists(atPath: volume.appending(path: file).path), "trashed a stale mark: \(file)")
    check(model.root!.size == marking, "total after a stale mark: \(file)")
    check(model.selected == nil && model.current === node("p"), "stale selection or folder: \(file)")
    model.navigate(to: nil)
}

// Shared copies: the zeroed one is flagged, up to its folder, also after a
// folder rescan, and listed although empty. Empty items stay hidden.
try reset(["a", "b"])
try write("a/file", mib: 4)
try files.linkItem(at: volume.appending(path: "a/file"), to: volume.appending(path: "b/link"))
files.createFile(atPath: volume.appending(path: "empty").path, contents: nil)
_ = await fullScan()
let copy = child("a").size == 0 ? "a" : "b"
for again in [false, true] {
    if again { _ = await rescan(copy) }
    check(child(copy).isShared && child(copy).children[0].isShared, "shared flag, rescan: \(again)")
    check(!child(copy == "a" ? "b" : "a").isShared, "charged copy flagged as shared")
    check(model.root!.listedChildren.map(\.name).last == copy, "shared folder not listed last")
    check(!model.root!.listedChildren.contains { $0.name == "empty" }, "empty file listed")
}

// Largest files: by size across folders, limited; nothing while scanning.
try reset(["a/deep", "b"])
for (path, mib) in [("a/one", 1), ("a/deep/five", 5), ("b/three", 3), ("four", 4), ("two", 2)] {
    try write(path, mib: mib)
}
_ = await fullScan()
func names(_ limit: Int) -> [String] { model.root!.largestFiles(limit: limit).map(\.name) }
check(names(3) == ["five", "four", "three"], "largest files: \(names(3))")
check(names(100) == ["five", "four", "three", "two", "one"], "all files: \(names(100))")
check(await model.largestFiles(below: child("a"))?.files.map(\.name) == ["five", "one"], "below a folder")
model.rescan(child("a"))
check(await model.largestFiles(below: model.root!) == nil, "largest files during a scan")
await settle()

// A marked item inside a marked folder counts once, marked and freed.
let nested = child("a")
let deep = nested.children.first { $0.name == "deep" }!
model.toggleMark(nested)
model.toggleMark(deep.children[0])
check(model.markedTotal == nested.size, "nested marks counted twice")
check(model.isDoomed(deep) && !model.isMarked(deep), "item inside a marked folder")
model.drill(into: deep)
check(model.path == [nested, deep], "drill through two levels")
let rest = model.root!.size - nested.size, logged = ReclaimedLog.shared.total, freed = nested.size
model.cleanMarked()
check(model.root!.size == rest, "size after trashing nested marks")
check(ReclaimedLog.shared.total - logged == freed, "freed total with nested marks")
check(model.path.isEmpty, "still inside a trashed folder")

// A tree that goes away while the largest files are being read yields nothing:
// walking the parents of what was read would trap. Nothing here holds a node.
// The order is forced: holding the tree lock keeps the reader out, so the
// request is still waiting, not returned, when the tree goes away. Run with the
// read after the departure and with the read before it.
try reset(["a/deep/deeper", "b"])
for (path, mib) in [("a/one", 1), ("a/deep/deeper/five", 5), ("b/three", 3)] { try write(path, mib: mib) }
func node(at names: [String]) -> FileNode {
    names.reduce(model.root!) { dir, name in dir.children.first { $0.name == name }! }
}
let departures: [(String, () -> Void)] = [
    ("goHome", { model.goHome() }),
    ("a folder rescan of an ancestor", { model.rescan(child("a")) }),
    ("a full rescan", { model.rescan() }),
]
// Locks and semaphores are not for async code, hence the functions. Blocking the
// main thread on them is the point: the request can't resume meanwhile.
let read = DispatchSemaphore(value: 0)
func holdTree() { model.treeLock.lock() }
func releaseTree() { model.treeLock.unlock() }
func awaitRead() { read.wait() }
model.largestReadDone = { [read] in read.signal() }
for (what, leave) in departures {
    for readFirst in [false, true] {
        _ = await fullScan()
        var asked = false
        holdTree()
        let inFlight = Task {
            asked = true
            return await model.largestFiles(below: node(at: ["a", "deep", "deeper"])) != nil
        }
        while !asked { await Task.yield() }     // it has run up to its await
        if readFirst {
            releaseTree()
            awaitRead()
            leave()
        } else {
            leave()
            releaseTree()
            awaitRead()
        }
        check(await inFlight.value == false, "largest files from before \(what), read first: \(readFirst)")
        await settle()
    }
}

model.largestReadDone = nil

// After a folder rescan only nodes of the current tree are found, and views are
// told to rebuild when it starts and when it swaps.
_ = await fullScan()
var tree = model.treeID
model.rescan(child("a"))
check(model.treeID != tree, "views not rebuilt when a rescan starts")
tree = model.treeID
await settle()
check(model.treeID != tree, "views not rebuilt after the swap")
func attached(_ node: FileNode) -> Bool {
    var n = node
    while let p = n.parent {
        if !p.children.contains(n) { return false }
        n = p
    }
    return n === model.root
}
let fresh = await model.largestFiles(below: model.root!)!.files
check(fresh.map(\.name) == ["five", "three", "one"] && fresh.allSatisfy(attached), "largest files after a rescan")

// The live tree: deeper than the live levels, with shared data (kept within one
// folder, so that which copy is charged doesn't depend on walk order).
try reset(["l1/l2/l3/l4/l5", "l1/l2/l3/other/deeper", "l1/hollow", "w"])
for (path, mib) in [("top", 1), ("l1/a", 1), ("l1/l2/b", 2), ("l1/l2/l3/c", 1), ("l1/l2/l3/l4/d", 3),
                    ("l1/l2/l3/l4/l5/e", 2), ("l1/l2/l3/other/deeper/f", 1), ("w/g", 1)] {
    try write(path, mib: mib)
}
try files.linkItem(at: volume.appending(path: "l1/l2/l3/l4/l5/e"),
                   to: volume.appending(path: "l1/l2/l3/l4/l5/e2"))
try files.copyItem(at: volume.appending(path: "w/g"), to: volume.appending(path: "w/g2"))

/// Every folder as "path size shared", sorted.
func dump(_ node: FileNode, _ path: String = "") -> [String] {
    ["\(path) \(node.size) \(node.isShared) \(node.children.count)"]
        + node.children.sorted { $0.name < $1.name }.flatMap { dump($0, path + "/" + $0.name) }
}
/// Each folder is the sum of its children, or is still marked unfinished.
func consistent(_ node: FileNode) -> Bool {
    guard node.isDirectory else { return true }
    let sum = node.children.reduce(Int64(0)) { $0 + $1.size }
    return (sum == node.size || (model.unfinished.contains(node.id) && sum < node.size))
        && node.children.allSatisfy { $0.parent === node && consistent($0) }
}
func emptyRoot() -> FileNode { FileNode(name: "r", isDirectory: true, parent: nil, fixedURL: volume) }

// Built entirely off the main thread, as folder rescans do it.
let offMain = emptyRoot(), whole = NodeBuffer()
await Scanner.scanStreaming(volume, parent: offMain, progress: ScanProgress(), buffer: whole, liveLevels: 0)
for case .finished(_, let children) in whole.drain().events { offMain.children = children; offMain.total() }
let finished = dump(offMain)
check(finished.count > 10, "nothing scanned")

_ = await fullScan()
check(dump(model.root!) == finished, "live tree differs from a finished scan")
check(model.unfinished.isEmpty, "folders left unfinished")

// Clean Up measures a folder with the same call, keeping only the byte counter.
let counter = ScanProgress()
await Scanner.scanStreaming(volume, parent: emptyRoot(), progress: counter)
check(counter.bytes == model.root!.size && counter.bytes > 0,
      "cleanup size \(counter.bytes), full scan \(model.root!.size)")

// The same, one event at a time: every state in between is consistent.
model.goHome()
let stepped = emptyRoot(), feed = NodeBuffer(), step = NodeBuffer()
await Scanner.scanStreaming(volume, parent: stepped, progress: ScanProgress(), buffer: feed)
check(stepped.children.isEmpty, "the scanner wrote to a live folder")
for event in feed.drain().events {
    switch event {
    case .found(let folder, let nodes): step.found(folder, nodes)
    case .finished(let folder, let children): step.finished(folder, children)
    }
    model.apply(step)
    check(consistent(stepped), "inconsistent live tree")
}
check(dump(stepped) == finished && model.unfinished.isEmpty, "stepped tree differs")
model.goHome()

// Reserved space: parts fill the disk, are labelled by state, and after the
// scan the remainder is the path bar's figure.
let diskRoot = model.begin(volume, disk: DiskSpace(capacity: 100, used: 60))
func spaces() -> [String] { model.reserved(for: diskRoot).map { "\($0.name) \($0.size)" } }
check(spaces() == ["Not scanned yet 60", "Free space 40"], "first frame: \(spaces())")
step.found(diskRoot, [FileNode(name: "a", isDirectory: false, size: 45, parent: diskRoot)])
model.apply(step)
check(spaces() == ["Not scanned yet 15", "Free space 40"], "part way: \(spaces())")
check(model.parts(of: diskRoot).found == 0.45 && model.parts(of: diskRoot).reserved.last!.to == 1, "shares")
model.finish(step, unreadable: [:])
check(spaces() == ["Not in scan 15", "Free space 40"] && model.notInScan == 15, "finished: \(spaces())")
_ = model.begin(volume, disk: DiskSpace(capacity: 100, used: 60))
model.cancelScan()
check(model.reserved(for: model.root!).map(\.name) == ["Not scanned", "Free space"], "cancelled")
model.goHome()

// Leaving a scan forgets its unreadable folders.
_ = model.begin(volume, disk: nil)
model.finish(step, unreadable: ["/x": EACCES])
model.goHome()
check(model.unreadable.isEmpty, "unreadable kept at home")

// Fixed order while live: an item keeps the place it got, later ones follow it,
// small ones share one "Other". Size order returns at the end.
let live = model.begin(volume, disk: DiskSpace(capacity: 100_000, used: 90_000))
func arrive(_ name: String, _ size: Int64) -> FileNode {
    let node = FileNode(name: name, isDirectory: false, size: size, parent: live)
    step.found(live, [node])
    model.apply(step)
    return node
}
func order() -> [String] { model.shown(live).map(\.name) }
_ = arrive("b", 200)
_ = arrive("tiny", 1)
_ = arrive("small", 2)
check(order() == ["b", "Other"], "small items: \(order())")
let c = arrive("c", 900)
check(order() == ["b", "c", "Other"], "appended after earlier: \(order())")
func hued() -> [String: Int] {
    let hues = model.hues(model.root!)
    return Dictionary(uniqueKeysWithValues: model.root!.children.compactMap { n in hues[n.id].map { (n.name, $0) } })
}
check(hued() == ["b": 0, "c": 1], "hue order: \(hued())")
check(model.listed(live).map(\.name) == ["b", "c", "Other"], "list order")
model.drill(into: model.shown(live).last!)
_ = arrive("tinier", 1)
check(model.current!.children.count == 3 && model.current!.size == 4, "open Other not kept current")
step.finished(live, live.children)
model.finish(step, unreadable: [:])
check(order() == ["b", "c", "Other"] && !model.isLive, "order lost at the end: \(order())")
check(model.notInScan == 90_000 - live.size, "remainder differs from the disk's")
model.goHome()

// Six hues in turn, by place. A big item arriving late takes the next one and
// no other item changes.
let late = model.begin(volume, disk: nil)
func add(_ folder: FileNode, _ name: String, _ size: Int64, isDirectory: Bool = false) -> FileNode {
    let node = FileNode(name: name, isDirectory: isDirectory, size: size, parent: folder)
    step.found(folder, [node])
    model.apply(step)
    return node
}
for (name, size): (String, Int64) in [("t1", 9), ("t2", 3), ("mid", 4000), ("t3", 500), ("t4", 600), ("t5", 700), ("t6", 800), ("t7", 900)] {
    _ = add(late, name, size)
    _ = model.shown(late)
}
let held = hued()
check(held.count == 8 && held["t6"] == 0 && held["t7"] == 1, "hues by place: \(held)")
_ = add(late, "big", 100_000)
var expected = held
expected["big"] = 2
check(hued() == expected, "late big item: \(hued()), before \(held)")
model.goHome()

// The order and the hues on screen survive the end of the scan, a cancel and
// drilling in and out.
struct Listing: Equatable { let shown, listed: [ObjectIdentifier]; let hues: [ObjectIdentifier: Int] }
func look(_ folders: [FileNode]) -> [Listing] {
    folders.map { Listing(shown: model.shown($0).map(\.id), listed: model.listed($0).map(\.id), hues: model.hues($0)) }
}
/// Arrival order differs from size order in all three folders.
func liveTree() -> [FileNode] {
    let top = model.begin(volume, disk: nil)
    let first = add(top, "first", 0, isDirectory: true), second = add(top, "second", 0, isDirectory: true)
    _ = add(top, "file", 50)
    for folder in [first, second] {
        _ = add(folder, "small", 10)
        _ = add(folder, "large", 1000)
    }
    return [top, first, second]
}
for cancel in [false, true] {
    let folders = liveTree(), before = look(folders)
    check(model.shown(folders[0]).map(\.name) == ["first", "second", "file"], "live order")
    if cancel { model.cancelScan() } else { model.finish(step, unreadable: [:]) }
    check(look(folders) == before, "order or hues changed at the end, cancel: \(cancel)")
    model.drill(into: folders[1])
    check(look(folders) == before, "order or hues changed by drilling in")
    model.goUp()
    check(look(folders) == before, "order or hues changed by drilling out")
    check(model.listed(folders[1], kept: false).map(\.name) == ["large", "small"], "a new list is by size")
    model.goHome()
}

// Bytes from below the live levels, until the folder's own children arrive.
let top = emptyRoot(), folder = FileNode(name: "deep", isDirectory: true, parent: top)
step.found(top, [folder])
step.credit(folder, bytes: 5)
model.apply(step)
check(top.size == 5 && folder.size == 5 && model.unfinished.contains(folder.id), "credit")
step.credit(folder, bytes: 2)
step.finished(folder, [FileNode(name: "f", isDirectory: false, size: 7, parent: folder)])
model.apply(step)
check(top.size == 7 && folder.size == 7 && model.unfinished.isEmpty, "credit counted twice")

// Trash is refused during any scan.
model.scan(dropped: volume)
model.toggleMark(FileNode(name: "top", isDirectory: false, size: 1, parent: model.root!))
check(model.isScanning && !model.canTrash, "trash allowed during a scan")
model.cleanMarked()
check(files.fileExists(atPath: volume.appending(path: "top").path), "trashed during a scan")
model.clearMarks()
await settle()
check(model.canTrash, "trash still blocked after the scan")

// Cancel and goHome with a scan under way.
for i in 0..<20_000 {
    files.createFile(atPath: volume.appending(path: "l1/l2/l3/l4/l5/\(i)").path, contents: nil)
}
for _ in 0..<5 {
    model.scan(dropped: volume)
    while model.isScanning && model.root!.children.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
    model.cancelScan()
    check(consistent(model.root!), "inconsistent tree after a cancel")
    model.scan(dropped: volume)
    try? await Task.sleep(for: .milliseconds(2))
    model.goHome()
    check(model.root == nil && model.unfinished.isEmpty && !model.isScanning, "goHome mid-scan")
}
_ = await fullScan()
check(consistent(model.root!) && model.unfinished.isEmpty, "scan after goHome")

// Cloud-only folders we refuse to download are not "unreadable".
let registry = DirRegistry(rootPath: "/")
registry.failed("/cloud", EDEADLK)
check(registry.unreadable.isEmpty, "EDEADLK counted as unreadable")

// Each (clone id, size) and each hardlinked file counts once, in any order:
// an unrelated file reusing a clone's id is charged in full.
func charge(_ files: [(size: Int64, link: UInt64)]) -> Int64 {
    var entries = files.map {
        Scanner.DirEntry(name: "f", isDir: false, isLink: false, size: $0.size,
                         shared: ShareKey(dev: 1, clone: 1, link: $0.link))
    }
    DirRegistry(rootPath: "/").charge(&entries)
    return entries.reduce(0) { $0 + $1.size }
}
for sizes: [Int64] in [[4, 10], [10, 4], [4, 4, 10], [10, 4, 4]] {
    check(charge(sizes.map { ($0, 0) }) == 14, "id reuse in order \(sizes)")
}
for sizes: [Int64] in [[4, 6, 4], [6, 4, 4], [4, 4, 6]] {
    check(charge(sizes.map { ($0, 0) }) == 10, "three files in order \(sizes)")
}
for links: [UInt64] in [[2, 0], [0, 2], [2, 2, 0], [0, 2, 2]] {
    check(charge(links.map { (4, $0) }) == 4, "hardlinked clone in order \(links)")
}

// Orders let go of what a folder rescan or a trash removes, before it is freed:
// their nodes' parents are unowned.
func attachedItems(_ folders: [FileNode]) -> Bool {
    folders.allSatisfy { folder in
        (model.shown(folder) + model.listed(folder)).allSatisfy { item in
            item.isAggregate ? item.children.allSatisfy(folder.children.contains) : folder.children.contains(item)
        } && model.listed(folder).allSatisfy(attached)
    }
}
try reset(["p/x/y", "q"])
for (path, mib) in [("p/x/y/f", 2), ("p/x/g", 1), ("p/h", 1), ("q/i", 1), ("j", 1)] { try write(path, mib: mib) }
for trash in [false, true] {
    // Fed by hand: a scan this small is over before anything is drawn.
    let top = model.begin(volume, disk: nil)
    let p = add(top, "p", 0, isDirectory: true), x = add(p, "x", 0, isDirectory: true)
    let y = add(x, "y", 0, isDirectory: true)
    _ = add(y, "f", 2 << 20); _ = add(x, "g", 1 << 20); _ = add(p, "h", 1 << 20)
    _ = add(top, "j", 1 << 20)
    _ = look([top, p, x, y])
    model.finish(step, unreadable: [:])
    if trash {
        model.toggleMark(x)
        model.cleanMarked()
        check(model.lastError == nil, model.lastError ?? "")
        check(attachedItems([top, p]), "orders after trash")
        check(model.listed(p).map(\.name) == ["h"], "trashed item still listed")
        check(!model.isOrdered(x) && !model.isOrdered(y), "order of a trashed folder kept")
    } else {
        model.rescan(p)
        await settle()
        check(attachedItems([top, child("p")]), "orders after a folder rescan")
        check(model.isOrdered(top), "the parent lost its order")
        check(!model.isOrdered(child("p")), "order of the rescanned folder kept")
    }
    model.goHome()
}

// Sunburst zoom: it starts as one chart and ends as the other.
model.goHome()
let chartRoot = model.begin(volume, disk: DiskSpace(capacity: 100_000, used: 90_000))
let outer = add(chartRoot, "outer", 0, isDirectory: true)
let inner = add(outer, "inner", 0, isDirectory: true)
let innermost = add(inner, "innermost", 0, isDirectory: true)
_ = add(innermost, "leaf", 8_000)
_ = add(inner, "beside", 4_000)
_ = add(outer, "more", 6_000)
let sibling = add(chartRoot, "sibling", 0, isDirectory: true)
_ = add(sibling, "one", 20_000)
let dust = add(chartRoot, "dust", 0, isDirectory: true)
_ = add(dust, "speck", 40)
_ = add(chartRoot, "mote", 30)
_ = model.shown(chartRoot)      // drawn while live: small items share an "Other"
model.finish(step, unreadable: [:])
let lumped = model.shown(chartRoot).last!
check(lumped.isAggregate && lumped.children.contains(dust), "no Other to zoom into")

func chart(_ folder: FileNode) -> [Arc] {
    let parts = model.parts(of: folder)
    return Sunburst.arcs(Sunburst.slices(of: folder, model, found: parts.found), parts.reserved,
                         marked: [], EnvironmentValues())
}
func zoom(_ old: FileNode, _ new: FileNode, from: [Arc]? = nil) -> Zoom {
    Sunburst.zoom(from: from ?? chart(old), of: old, to: chart(new), of: new, model, reduceMotion: false)
}
func seen(_ arcs: [Arc]) -> [Arc] { arcs.filter { $0.look.alpha > 0 } }
func same(_ a: [Arc], _ b: [Arc]) -> Bool {
    a.count == b.count && a.allSatisfy { x in b.contains { $0.key == x.key && $0.look == x.look } }
}
func close(_ a: Look, _ b: Look) -> Bool {
    func numbers(_ l: Look) -> [Double] { [l.start, l.end, l.inner, l.outer, l.line, l.alpha] }
    func colors(_ c: Color.Resolved) -> [Float] { [c.red, c.green, c.blue, c.opacity] }
    return zip(numbers(a), numbers(b)).allSatisfy { abs($0 - $1) < 1e-9 }
        && zip(colors(a.color), colors(b.color)).allSatisfy { abs($0 - $1) < 1e-6 }
}
check(chart(chartRoot).contains { $0.key == .space(.free) }, "no reserved part to zoom")
for (what, old, new): (String, FileNode, FileNode) in [
    ("in", chartRoot, outer), ("in from a folder", outer, inner), ("two levels", chartRoot, inner),
    ("into Other", chartRoot, lumped), ("through Other", chartRoot, dust),
    ("out of Other's folder", dust, lumped), ("unrelated", outer, sibling),
] {
    for (from, to) in [(old, new), (new, old)] {
        let z = zoom(from, to)
        check(same(seen(z.arcs(at: 0)), chart(from)), "zoom \(what): first frame")
        check(same(seen(z.arcs(at: 1)), chart(to)), "zoom \(what): last frame")
        let half = seen(z.arcs(at: 0.4))
        check(same(seen(zoom(to, chartRoot, from: half).arcs(at: 0)), half), "zoom \(what): retarget")
    }
    if what == "unrelated" { continue }
    let there = zoom(old, new), back = zoom(new, old)
    for t in [0, 0.25, 0.4, 0.5, 1] {
        let a = there.arcs(at: t), b = back.arcs(at: 1 - t)
        check(a.count == b.count && a.allSatisfy { x in b.contains { $0.key == x.key && close($0.look, x.look) } },
              "zoom \(what): out is not in reversed at \(t)")
    }
}
// The folder opened shrinks into the hole.
let opened = zoom(chartRoot, outer).arcs(at: 1).first { $0.key == .node(outer.id) }!
check(opened.slot == Slot(ring: -1, start: 0, end: 1) && opened.look.alpha == 0, "opened folder: \(opened.slot)")
// Frames count at most 1/30 s each, and a date only once.
let timed = zoom(chartRoot, outer), start = Date()
check(timed.advance(to: start) == 0, "first frame progress")
let slow = timed.advance(to: start + 5)
check(slow < 0.2 && timed.advance(to: start + 5) == slow, "slow frame: \(slow)")
model.goHome()

print("ok: cancelled scan, folder rescan, trash, hardlinks, clones, id reuse, crash, shared, largest, nested marks, sunburst zoom")
