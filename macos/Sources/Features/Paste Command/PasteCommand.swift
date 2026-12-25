#if os(macOS)
import AppKit
import GhosttyKit

/// Runs the user's `paste-command` when they paste an image or copied files.
enum PasteCommand {
    enum Result: Equatable {
        /// Paste this text.
        case paste(String)

        /// The command doesn't want this paste, so it should behave normally.
        case notHandled

        /// Paste nothing and show this message.
        case failed(String)
    }

    /// The exit code a command uses to say that it doesn't want a paste.
    static let notHandledExitCode: Int32 = 10

    /// Runs the command if the pasteboard has something for it. Returns false if it
    /// doesn't, in which case the paste should continue normally.
    static func handle(
        _ command: String,
        pasteboard: NSPasteboard,
        for surfaceView: Ghostty.SurfaceView
    ) -> Bool {
        guard let surface = surfaceView.surface else { return false }
        guard let files = files(from: pasteboard) else { return false }

        // Kept so that a paste the command doesn't want can be replayed as the same key.
        let event = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0 : nil }

        run(command, files: files, pid: ghostty_surface_foreground_pid(surface)) { [weak surfaceView] result in
            guard let surfaceView else { return }
            switch result {
            case .paste(let text):
                surfaceView.surfaceModel?.sendText(text)

            case .notHandled:
                surfaceView.skipPasteCommand = true
                defer { surfaceView.skipPasteCommand = false }
                if let event {
                    surfaceView.keyDown(with: event)
                } else {
                    surfaceView.paste(nil)
                }

            case .failed(let message):
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Couldn’t Paste"
                alert.informativeText = message
                if let window = surfaceView.window {
                    alert.beginSheetModal(for: window)
                } else {
                    alert.runModal()
                }
            }
        }

        return true
    }

    /// The files to give the command, or nil if the pasteboard has none. An image is
    /// saved to a file first. An image that comes with text is a text paste.
    static func files(
        from pasteboard: NSPasteboard,
        directory: URL = temporaryDirectory
    ) -> [String]? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            return urls.allSatisfy(\.isFileURL) ? urls.map(\.path) : nil
        }

        guard pasteboard.string(forType: .string) == nil else { return nil }
        guard let png = png(from: pasteboard) else { return nil }

        removeOldFiles(in: directory)
        let name = "paste-\(UUID().uuidString.prefix(8).lowercased()).png"
        let file = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try png.write(to: file)
        } catch {
            Ghostty.logger.warning("failed to save pasted image: \(error)")
            return nil
        }

        return [file.path]
    }

    /// Runs the command in the background and calls back once on the main thread.
    static func run(
        _ command: String,
        files: [String],
        pid: UInt64,
        timeout: TimeInterval = 60,
        completion: @escaping @MainActor (Result) -> Void
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = files
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        var environment = ProcessInfo.processInfo.environment
        environment["GHOSTTY_PASTE_PID"] = pid == 0 ? nil : String(pid)
        process.environment = environment

        // Only touched on the main thread.
        var finished = false
        let finish = { (result: Result) in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                completion(result)
            }
        }

        do {
            try process.run()
        } catch {
            finish(.failed("The paste command couldn’t start: \(command)\n\n\(error.localizedDescription)"))
            return
        }

        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.asyncAfter(deadline: .now() + timeout) {
            guard process.isRunning else { return }
            process.terminate()
            finish(.failed("The paste command took longer than \(Int(timeout)) seconds."))
        }

        // Both pipes are read at once so that neither can fill up and block the command.
        var errorData = Data()
        let group = DispatchGroup()
        queue.async(group: group) {
            errorData = errors.fileHandleForReading.readDataToEndOfFile()
        }
        queue.async {
            let outputData = output.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            process.waitUntilExit()
            finish(result(
                exitCode: process.terminationStatus,
                output: String(decoding: outputData, as: UTF8.self),
                errors: String(decoding: errorData, as: UTF8.self)))
        }
    }

    private static func result(exitCode: Int32, output: String, errors: String) -> Result {
        switch exitCode {
        case 0:
            var text = output
            while text.last?.isNewline == true { text.removeLast() }
            return .paste(text)

        case notHandledExitCode:
            return .notHandled

        default:
            let message = errors.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? "The paste command failed with exit code \(exitCode)." : message)
        }
    }

    // MARK: Images

    static var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ghostty-paste", isDirectory: true)
    }

    private static func png(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Images stay for a day, because a local program may read them after the paste.
    private static func removeOldFiles(in directory: URL) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let date, date.timeIntervalSinceNow < -24 * 60 * 60 {
                try? manager.removeItem(at: file)
            }
        }
    }
}
#endif
