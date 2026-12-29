// App model checks, run by bench/check.sh against an empty volume.
import Foundation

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

// Cancelled scan, then a rescan: a partial tree has no remainder.
model.scan(dropped: volume)
model.cancelScan()
model.rescan(model.root!)
await settle()
check(model.usedSpace == nil, "remainder after a cancelled scan")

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

// Trashing leaves the remainder alone.
let before = model.notInScan
model.toggleMark(child("big"))
model.cleanMarked()
check(model.lastError == nil, model.lastError ?? "")
check(model.root!.size == total - 8 << 20, "size after trashing")
check(model.notInScan == before, "trashed bytes moved into Not in scan")

// Cloud-only folders we refuse to download are not "unreadable".
let registry = DirRegistry(rootPath: "/")
registry.failed("/cloud", EDEADLK)
check(registry.unreadable.isEmpty, "EDEADLK counted as unreadable")

// Same id, different sizes. "a/shared" is a real clone: the group is charged at
// its largest size. "b/plain" shares nothing, so its id is a collision and it
// is charged in full. Neither depends on walk order.
try Data(repeating: 3, count: 4096).write(to: volume.appending(path: "b/plain"))
for (name, want) in [("a/shared", Int64(5)), ("b/plain", 9)] {
    let fd = open(volume.path, O_RDONLY)
    for sizes: [Int64] in [[4, 5], [5, 4]] {
        var entries = sizes.map {
            Scanner.DirEntry(name: name, isDir: false, isLink: false, size: $0,
                             shared: ShareKey(dev: 1, id: 1))
        }
        DirRegistry(rootPath: "/").charge(&entries, in: fd)
        check(entries.reduce(0) { $0 + $1.size } == want, "\(name) charged in order \(sizes)")
    }
    close(fd)
}

print("ok: cancelled scan, folder rescan, trash, dataless folder, id reuse")
