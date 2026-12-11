import AppKit

/// Opened straight from the release disk image (a read-only volume): copies the app into Applications
/// (~/Applications without write access there), relaunches it from there and ejects the image.
/// A no-op anywhere writable: once installed and in development builds.
enum VoiceMessagesInstaller {
    static func installIfNeeded() {
        let source = Bundle.main.bundleURL
        guard (try? source.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true else { return }
        let fm = FileManager.default
        let folder = fm.isWritableFile(atPath: "/Applications")
            ? URL(fileURLWithPath: "/Applications") : fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let target = folder.appendingPathComponent(source.lastPathComponent)

        // An installed copy may be running: it has to quit before it is replaced.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
            .filter { $0 != .current }
        running.forEach { $0.terminate() }
        let deadline = Date(timeIntervalSinceNow: 5)
        while running.contains(where: { kill($0.processIdentifier, 0) == 0 }), Date() < deadline { usleep(100_000) }
        running.forEach { $0.forceTerminate() }

        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        } catch {
            return  // keep running from the disk image
        }

        // The image's device; when Gatekeeper runs the app translocated, the image folder it mirrors.
        var fs = statfs()
        statfs(source.path, &fs)
        let image = withUnsafeBytes(of: fs.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        // After this process exits: drop the download quarantine (Gatekeeper has just approved this app),
        // open the installed copy and eject the image.
        let script = """
            while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done
            xattr -dr com.apple.quarantine "$0"
            open "$0"
            for i in 1 2 3 4 5 6 7 8 9 10; do hdiutil detach "$1" -quiet && break; sleep 0.5; done
            """
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, target.path, image]
        try? shell.run()
        exit(0)
    }
}
