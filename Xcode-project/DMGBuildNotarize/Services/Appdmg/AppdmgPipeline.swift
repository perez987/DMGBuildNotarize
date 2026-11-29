import Foundation
import ImageIO

/// Swift port of appdmg's build pipeline (LinusU/node-appdmg 0.6.6, `lib/appdmg.js`,
/// MIT licence): the same steps, the same macOS tools (`hdiutil`, `ditto`, `tiffutil`,
/// `bless`), the same `.DS_Store` (see `DSStoreWriter`).
///
/// Every tool runs through `run`, so the caller can show progress and cancel the
/// running process. The cleanup steps (unmount, delete the temporary image, delete
/// the target on failure) always run, also after an error or a cancel.
extension AppdmgBuilder {
    /// Runs a tool and returns its exit code and its combined stdout and stderr.
    typealias Runner =
        @MainActor (_ executable: String, _ arguments: [String]) async -> (
            exitCode: Int32, output: String
        )

    enum PipelineError: LocalizedError {
        /// The wording "Target already exists" is appdmg's; keep it in the log.
        case targetExists(URL)
        case cancelled
        case missingFile(String)
        case toolFailed(step: String, exitCode: Int32, output: String)
        case failed(step: String, reason: String)

        var errorDescription: String? {
            switch self {
            case .targetExists:
                return "Target already exists"
            case .cancelled:
                return "Cancelled"
            case .missingFile(let path):
                return "\"\(path)\" not found"
            case .toolFailed(let step, let exitCode, let output):
                let details = output.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                return "\(step) failed (exit \(exitCode))"
                    + (details.isEmpty ? "" : ":\n\(details)")
            case .failed(let step, let reason):
                return "\(step) failed: \(reason)"
            }
        }
    }

    @MainActor
    static func build(
        _ invocation: Invocation,
        run: @escaping Runner,
        log: (String) -> Void,
        isCancelled: () -> Bool
    ) async throws {
        let spec = invocation.spec
        let target = invocation.dmgURL
        let fileManager = FileManager.default

        var cleanups: [(name: String, action: () async -> Void)] = []
        var didFail = true
        var mountPath: String?

        let stepNames = [
            "Looking for target",
            "Looking for files",
            "Calculating size of image",
            "Creating temporary image",
            "Mounting temporary image",
            "Making hidden background folder",
            "Copying background",
            "Creating links",
            "Copying files",
            "Making all the visuals",
            "Blessing image",
            "Unmounting temporary image",
            "Finalizing image",
        ]
        var stepIndex = 0
        func step(_ name: String) throws {
            guard !isCancelled() else { throw PipelineError.cancelled }
            stepIndex += 1
            let counter = String(format: "[%2d/%d]", stepIndex, stepNames.count)
            log("\(counter) \(name)…\n")
        }

        func tool(
            _ stepName: String,
            _ executable: String,
            _ arguments: [String]
        ) async throws -> String {
            let result = await run(executable, arguments)
            guard !isCancelled() else { throw PipelineError.cancelled }
            guard result.exitCode == 0 else {
                throw PipelineError.toolFailed(
                    step: stepName,
                    exitCode: result.exitCode,
                    output: result.output
                )
            }
            return result.output
        }

        func detach(_ path: String) async {
            // hdiutil exits with 16 ("Resource busy") while Spotlight & co. still look at
            // the volume; retry with a growing delay, as appdmg does.
            for attempt in 0..<6 {
                let result = await run("/usr/bin/hdiutil", ["detach", path])
                if result.exitCode == 0 { return }
                if result.exitCode != 16 || attempt == 5 {
                    _ = await run(
                        "/usr/bin/hdiutil",
                        ["detach", path, "-force"]
                    )
                    return
                }
                try? await Task.sleep(for: .seconds(1 << attempt))
            }
        }

        // Cleanups are async, so they run at the end of the do/catch below, not in a defer.
        func runCleanups() async {
            for cleanup in cleanups.reversed() {
                await cleanup.action()
            }
            cleanups.removeAll()
        }

        do {
            // Looking for target: create it exclusively so a DMG is never overwritten.
            try step(stepNames[0])
            let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd < 0 {
                if errno == EEXIST { throw PipelineError.targetExists(target) }
                throw PipelineError.failed(
                    step: stepNames[0],
                    reason: String(cString: strerror(errno))
                )
            }
            close(fd)
            cleanups.append(
                (
                    "unlink-target",
                    {
                        if didFail { try? fileManager.removeItem(at: target) }
                    }
                )
            )

            // Looking for files
            try step(stepNames[1])
            let files = spec.contents.filter { $0.kind == .file }
            let links = spec.contents.filter { $0.kind == .link }
            for file in files where !fileManager.fileExists(atPath: file.path) {
                throw PipelineError.missingFile(file.path)
            }

            // Calculating size of image: what the files take, plus room for the
            // file system and the background (same margin as appdmg).
            try step(stepNames[2])
            var megabytes = 0
            for file in files {
                let output = try await tool(
                    stepNames[2],
                    "/usr/bin/du",
                    ["-sm", file.path]
                )
                guard let size = Int(output.split(separator: "\t").first ?? "")
                else {
                    throw PipelineError.failed(
                        step: stepNames[2],
                        reason: "du -sm: \(output)"
                    )
                }
                megabytes += size
            }
            let imageMegabytes =
                Int((Double(megabytes) * 1.5).rounded(.up)) + 32

            // Creating temporary image
            try step(stepNames[3])
            let temporaryImage = invocation.workDirectory
                .appendingPathComponent("temporary.dmg")
            _ = try await tool(
                stepNames[3],
                "/usr/bin/hdiutil",
                [
                    "create", temporaryImage.path,
                    "-ov",
                    "-fs", spec.filesystem,
                    "-size", "\(imageMegabytes)m",
                    "-volname", spec.title,
                ]
            )
            cleanups.append(
                (
                    "unlink-temporary-image",
                    {
                        try? fileManager.removeItem(at: temporaryImage)
                    }
                )
            )

            // Mounting temporary image
            try step(stepNames[4])
            let attachOutput = try await tool(
                stepNames[4],
                "/usr/bin/hdiutil",
                [
                    "attach", temporaryImage.path,
                    "-nobrowse",
                    "-noverify",
                    "-noautoopen",
                ]
            )
            guard
                let mounted =
                    attachOutput
                    .split(separator: "\n")
                    .compactMap({ line -> String? in
                        guard let range = line.range(of: "/Volumes/") else {
                            return nil
                        }
                        return String(line[range.lowerBound...])
                            .trimmingCharacters(in: .whitespaces)
                    })
                    .last
            else {
                throw PipelineError.failed(
                    step: stepNames[4],
                    reason: "Failed to mount image"
                )
            }
            mountPath = mounted
            let mountURL = URL(fileURLWithPath: mounted, isDirectory: true)
            cleanups.append(
                (
                    "unmount-temporary-image",
                    {
                        if let path = mountPath { await detach(path) }
                    }
                )
            )

            // Making hidden background folder
            try step(stepNames[5])
            let backgroundFolder = mountURL.appendingPathComponent(
                ".background",
                isDirectory: true
            )
            try fileManager.createDirectory(
                at: backgroundFolder,
                withIntermediateDirectories: false
            )

            // Copying background: 1x + @2x become one Retina TIFF.
            try step(stepNames[6])
            var backgroundOnVolume: URL?
            if let background = spec.background {
                let ext = background.pathExtension
                let base = background.deletingPathExtension().lastPathComponent
                let retina = background.deletingLastPathComponent()
                    .appendingPathComponent("\(base)@2x.\(ext)")
                if fileManager.fileExists(atPath: retina.path) {
                    let tiff = backgroundFolder.appendingPathComponent(
                        "\(base).tiff"
                    )
                    _ = try await tool(
                        stepNames[6],
                        "/usr/bin/tiffutil",
                        [
                            "-cathidpicheck", background.path, retina.path,
                            "-out", tiff.path,
                        ]
                    )
                    backgroundOnVolume = tiff
                } else {
                    let copy = backgroundFolder.appendingPathComponent(
                        background.lastPathComponent
                    )
                    try fileManager.copyItem(at: background, to: copy)
                    backgroundOnVolume = copy
                }
            }

            // Creating links
            try step(stepNames[7])
            for link in links {
                try fileManager.createSymbolicLink(
                    atPath: mountURL.appendingPathComponent(link.displayName)
                        .path,
                    withDestinationPath: link.path
                )
            }

            // Copying files (ditto keeps the bundle's signature, symlinks and xattrs).
            try step(stepNames[8])
            for file in files {
                _ = try await tool(
                    stepNames[8],
                    "/usr/bin/ditto",
                    [
                        file.path,
                        mountURL.appendingPathComponent(file.displayName).path,
                    ]
                )
            }

            // Making all the visuals
            try step(stepNames[9])
            var store = DSStoreWriter()
            store.iconSize = spec.iconSize
            store.backgroundColor = spec.backgroundColor
            store.backgroundPath = backgroundOnVolume?.path
            if let size = spec.windowSize {
                (store.windowWidth, store.windowHeight) = size
            } else if let background = spec.background,
                let size = imageSize(background)
            {
                (store.windowWidth, store.windowHeight) = size
            }
            if let position = spec.windowPosition {
                (store.windowX, store.windowY) = position
            }
            for item in spec.contents {
                store.setIconPosition(
                    name: item.displayName,
                    x: item.x,
                    y: item.y
                )
            }
            do {
                try store.write(
                    to: mountURL.appendingPathComponent(".DS_Store")
                )
            } catch {
                throw PipelineError.failed(
                    step: stepNames[9],
                    reason: error.localizedDescription
                )
            }

            // Blessing image (not possible, nor needed, on APFS).
            try step(stepNames[10])
            if spec.filesystem != "APFS" {
                var args = ["--folder", mounted]
                #if !arch(arm64)
                    args += ["--openfolder", mounted]
                #endif
                _ = try await tool(stepNames[10], "/usr/sbin/bless", args)
            }

            // Unmounting temporary image
            try step(stepNames[11])
            mountPath = nil
            await detach(mounted)

            // Finalizing image
            try step(stepNames[12])
            _ = try await tool(
                stepNames[12],
                "/usr/bin/hdiutil",
                [
                    "convert", temporaryImage.path,
                    "-ov",
                    "-format", spec.format,
                    "-imagekey", "zlib-level=9",
                    "-o", target.path,
                ]
            )

            didFail = false
            await runCleanups()
        } catch {
            await runCleanups()
            throw error
        }
    }

    private static func imageSize(_ url: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }
}
