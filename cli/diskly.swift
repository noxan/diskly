//
//  cli/diskly.swift
//  Diskly command-line breakdown: scan a folder with the app's scanner and
//  print the largest children as an indented bar chart (or JSON).
//
//  Scanner primitives come from Diskly/Scanner.swift, same as bench/bench.swift.
//      make cli
//      cli/diskly ~/Library --depth 2 --top 10 [--json]
//

import Foundation
import Darwin

final class Node: @unchecked Sendable {
    let name: String
    var size: Int64 = 0
    var items = 0
    var isDir = false
    var children: [Node] = []
    init(_ name: String) { self.name = name }
}

/// Walk one open directory: files inline, subdirs in parallel while gate slots
/// are free (same scheme as bench.swift / the app's Scanner.build).
func build(fd: Int32, path: String, _ node: Node, _ gate: ScanGate, _ registry: DirRegistry) async {
    node.isDir = true
    var dirs: [(Node, String)] = []
    for e in Scanner.entries(fd: fd, path: path, registry: registry) {
        let child = Node(e.name)
        if e.isDir && !e.isLink { dirs.append((child, path == "/" ? "/" + e.name : path + "/" + e.name)) }
        else { child.size = e.size }
        node.children.append(child)
    }
    await withTaskGroup(of: Void.self) { group in
        for (child, childPath) in dirs {
            let work = {
                let cfd = Scanner.openDir(at: fd, child.name, path: childPath, registry: registry)
                guard cfd >= 0 else { return }
                defer { close(cfd) }
                guard registry.shouldWalk(path: childPath, fd: cfd) else { return }
                await build(fd: cfd, path: childPath, child, gate, registry)
            }
            if gate.tryAcquire() {
                group.addTask { defer { gate.release() }; await work() }
            } else {
                await work()
            }
        }
    }
    node.size = node.children.reduce(0) { $0 + $1.size }
    node.items = node.children.reduce(node.children.count) { $0 + $1.items }
}

func human(_ b: Int64) -> String {
    var v = Double(b), i = 0
    let units = ["B", "K", "M", "G", "T"]
    while v >= 1000 && i < units.count - 1 { v /= 1024; i += 1 }
    return i == 0 ? "\(b)B" : String(format: "%.1f%@", v, units[i])
}

func bar(_ frac: Double, _ width: Int = 20) -> String {
    let eighths = Int((frac * Double(width * 8)).rounded())
    let partial = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]
    let s = String(repeating: "█", count: eighths / 8) + partial[eighths % 8]
    return s + String(repeating: " ", count: width - s.count)
}

func top(_ n: Node, _ k: Int) -> [Node] {
    Array(n.children.filter { $0.size > 0 }.sorted { $0.size > $1.size }.prefix(k))
}

func printTree(_ n: Node, path: String, depth: Int, topN: Int, indent: Int) {
    for c in top(n, topN) {
        let p = path == "/" ? "/" + c.name : path + "/" + c.name
        let pct = n.size > 0 ? Double(c.size) / Double(n.size) : 0
        let size = human(c.size).padding(toLength: 7, withPad: " ", startingAt: 0)
        print("\(String(repeating: "  ", count: indent))\(size) \(bar(pct)) \(String(format: "%3.0f%%", pct * 100)) \(p)\(c.isDir ? "/" : "")")
        if depth > 1 && c.isDir { printTree(c, path: p, depth: depth - 1, topN: topN, indent: indent + 1) }
    }
}

func json(_ n: Node, path: String, depth: Int, topN: Int) -> [String: Any] {
    var d: [String: Any] = ["path": path, "bytes": n.size, "items": n.items]
    if depth > 0 {
        d["children"] = top(n, topN).map {
            json($0, path: path == "/" ? "/" + $0.name : path + "/" + $0.name, depth: depth - 1, topN: topN)
        }
    }
    return d
}

let usage = "usage: diskly <path> [--depth N] [--top N] [--json]"
let help = """
\(usage)

Show what takes up space under <path>: largest items first, by allocated size.
Hardlinks and APFS clones count once. JSON "unreadable" is the number of
folders that could not be read (their contents are missing from the sizes).

options:
  --depth N   levels of subfolders to show (default: 1)
  --top N     largest items to show per folder (default: 20)
  --json      print JSON instead of a bar chart (default: off)
  -h, --help  show this help and exit

example:
  diskly ~/Library --depth 2 --top 10
"""

func badUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\ntry 'diskly --help'\n".utf8))
    exit(2)
}

@main
struct DisklyCLI {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            print(help)
            return
        }
        func opt(_ name: String, _ def: Int) -> Int {
            guard let i = args.firstIndex(of: name) else { return def }
            guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                badUsage("\(name) needs a positive integer")
            }
            args.removeSubrange(i...i + 1)
            return v
        }
        let depth = opt("--depth", 1), topN = opt("--top", 20)
        let asJSON = args.contains("--json")
        args.removeAll { $0 == "--json" }
        guard args.count == 1, !args[0].hasPrefix("-") else {
            badUsage(usage)
        }
        let path = (args[0] as NSString).standardizingPath
        let rootFD = Scanner.openDir(path)
        guard rootFD >= 0 else {
            FileHandle.standardError.write(Data("diskly: cannot open \(path)\n".utf8)); exit(1)
        }
        defer { close(rootFD) }
        let root = Node(path)
        let gate = ScanGate(limit: ProcessInfo.processInfo.activeProcessorCount)
        let registry = DirRegistry(rootPath: path)
        if registry.shouldWalk(path: path, fd: rootFD) {
            await build(fd: rootFD, path: path, root, gate, registry)
        }
        let unreadable = registry.unreadable.count
        if asJSON {
            var object = json(root, path: path, depth: depth, topN: topN)
            object["unreadable"] = unreadable
            let data = try! JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
        } else {
            let missed = unreadable > 0 ? ", \(unreadable) unreadable folders not counted" : ""
            print("\(human(root.size))  \(path)  (\(root.items) items\(missed))")
            printTree(root, path: path, depth: depth, topN: topN, indent: 0)
        }
    }
}
