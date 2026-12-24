import AppKit

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else {
    fail("usage: swift scripts/quit-staged-app.swift BUNDLE_ID STAGING_DIRECTORY")
}

let bundleID = CommandLine.arguments[1]
let stagingDirectory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    .resolvingSymlinksInPath().path
let previousInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { app in
    guard let runningBundle = app.bundleURL?.resolvingSymlinksInPath() else { return false }
    return runningBundle.pathExtension == "app"
        && runningBundle.deletingLastPathComponent().path == stagingDirectory
}

let timeout = ProcessInfo.processInfo.systemUptime + 10
var requested = Set<NSRunningApplication>()
while previousInstances.contains(where: { !$0.isTerminated }),
      ProcessInfo.processInfo.systemUptime < timeout {
    for app in previousInstances where !app.isTerminated && app.isFinishedLaunching && !requested.contains(app) {
        if app.terminate() { requested.insert(app) }
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
}
let stillRunning = previousInstances.filter { !$0.isTerminated }
if let app = stillRunning.first {
    let pids = stillRunning.map { String($0.processIdentifier) }.joined(separator: ", ")
    fail("\(app.localizedName ?? "The app") did not quit (PID \(pids)). Close the remaining instance and retry.")
}
