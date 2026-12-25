import AppKit
import Testing
@testable import Ghostty

@MainActor
struct PasteCommandTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PasteCommandTests-\(UUID().uuidString)")

    private func pasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        return pasteboard
    }

    private func imageRep() -> NSBitmapImageRep {
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    }

    private func run(
        _ script: String,
        files: [String] = [],
        pid: UInt64 = 0,
        timeout: TimeInterval = 10
    ) async throws -> PasteCommand.Result {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let command = directory.appendingPathComponent("command.sh")
        try "#!/bin/sh\n\(script)\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        return await withCheckedContinuation { continuation in
            PasteCommand.run(command.path, files: files, pid: pid, timeout: timeout) {
                continuation.resume(returning: $0)
            }
        }
    }

    // MARK: Which pastes the command gets

    @Test func textIsNotForTheCommand() {
        let pasteboard = pasteboard()
        pasteboard.setString("hello", forType: .string)
        #expect(PasteCommand.files(from: pasteboard, directory: directory) == nil)
    }

    @Test func emptyPasteboardIsNotForTheCommand() {
        #expect(PasteCommand.files(from: pasteboard(), directory: directory) == nil)
    }

    @Test func imageWithTextIsATextPaste() {
        let pasteboard = pasteboard()
        pasteboard.setData(imageRep().representation(using: .png, properties: [:]), forType: .png)
        pasteboard.setString("hello", forType: .string)
        #expect(PasteCommand.files(from: pasteboard, directory: directory) == nil)
    }

    @Test func pngIsSavedUnchanged() throws {
        let png = try #require(imageRep().representation(using: .png, properties: [:]))
        let pasteboard = pasteboard()
        pasteboard.setData(png, forType: .png)
        let files = try #require(PasteCommand.files(from: pasteboard, directory: directory))
        #expect(files.count == 1)
        #expect(files[0].hasSuffix(".png"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: files[0])) == png)
    }

    @Test func tiffIsSavedAsPNG() throws {
        let pasteboard = pasteboard()
        pasteboard.setData(imageRep().tiffRepresentation, forType: .tiff)
        let files = try #require(PasteCommand.files(from: pasteboard, directory: directory))
        let data = try Data(contentsOf: URL(fileURLWithPath: files[0]))
        #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func copiedFilesKeepTheirPaths() {
        let pasteboard = pasteboard()
        pasteboard.writeObjects([
            URL(fileURLWithPath: "/tmp/one file.txt") as NSURL,
            URL(fileURLWithPath: "/tmp/صورة.png") as NSURL,
        ])
        #expect(PasteCommand.files(from: pasteboard, directory: directory)
            == ["/tmp/one file.txt", "/tmp/صورة.png"])
    }

    @Test func copiedLinkIsNotForTheCommand() {
        let pasteboard = pasteboard()
        pasteboard.writeObjects([URL(string: "https://example.com")! as NSURL])
        #expect(PasteCommand.files(from: pasteboard, directory: directory) == nil)
    }

    // MARK: What the command's result does

    @Test func outputIsPastedWithoutTrailingNewlines() async throws {
        #expect(try await run("echo /tmp/a.png; echo") == .paste("/tmp/a.png"))
    }

    @Test func commandGetsFilesAndPID() async throws {
        let result = try await run(
            #"printf '%s|%s|%s' "$1" "$2" "$GHOSTTY_PASTE_PID""#,
            files: ["/tmp/one file", "/tmp/صورة"],
            pid: 42)
        #expect(result == .paste("/tmp/one file|/tmp/صورة|42"))
    }

    @Test func exitCode10IsNotHandled() async throws {
        #expect(try await run("echo ignored; exit 10") == .notHandled)
    }

    @Test func failureShowsTheErrorOutput() async throws {
        #expect(try await run("echo partial; echo no route >&2; exit 1") == .failed("no route"))
    }

    @Test func silentFailureStillHasAMessage() async throws {
        #expect(try await run("exit 3") == .failed("The paste command failed with exit code 3."))
    }

    @Test func largeOutputDoesNotBlock() async throws {
        let result = try await run("head -c 300000 /dev/zero | tr '\\0' e >&2; head -c 300000 /dev/zero | tr '\\0' o")
        #expect(result == .paste(String(repeating: "o", count: 300_000)))
    }

    @Test func slowCommandTimesOut() async throws {
        let result = try await run("sleep 5", timeout: 1)
        #expect(result == .failed("The paste command took longer than 1 seconds."))
    }

    @Test func missingCommandFails() async {
        let result = await withCheckedContinuation { continuation in
            PasteCommand.run("/nonexistent/paste.sh", files: [], pid: 0) { continuation.resume(returning: $0) }
        }
        guard case .failed(let message) = result else {
            Issue.record("expected a failure, got \(result)")
            return
        }
        #expect(message.contains("/nonexistent/paste.sh"))
    }
}
