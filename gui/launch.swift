import AppKit

let project = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let lockURL = project.appendingPathComponent("build/launch.lock")
let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
guard descriptor >= 0, flock(descriptor, LOCK_EX) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

let build = Process()
build.executableURL = project.appendingPathComponent("gui/build.sh")
let output = Pipe()
build.standardOutput = output
try build.run()
let appPath = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    .trimmingCharacters(in: .newlines)
build.waitUntilExit()
guard build.terminationStatus == 0 else { exit(build.terminationStatus) }

let app = URL(fileURLWithPath: appPath).resolvingSymlinksInPath()
let stamp = app.appendingPathComponent("Contents/Resources/build-fingerprint")
let built = try stamp.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
let identifier = Bundle(url: app)?.bundleIdentifier ?? "com.oulab.surface"
let instances = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
    $0.bundleURL?.resolvingSymlinksInPath().path == app.path
}

for instance in instances where (instance.launchDate ?? .distantPast) < built {
    instance.terminate()
    let deadline = Date().addingTimeInterval(6)
    while !instance.isTerminated && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    guard instance.isTerminated else {
        FileHandle.standardError.write(Data("Close the previous BRSH Ruler window and run the launcher again.\n".utf8))
        exit(1)
    }
}

if let current = instances.first(where: { !$0.isTerminated }) {
    current.activate()
} else {
    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    launcher.arguments = ["-n", app.path]
    try launcher.run()
    launcher.waitUntilExit()
    exit(launcher.terminationStatus)
}
