import Foundation

struct DmgBuildContext: Equatable {
    let workDirectory: URL
    let compressedImageURL: URL
    let finalOutputURL: URL
}

/// Builds the installer DMG with the built-in Swift port of appdmg (see `AppdmgBuilder`):
/// no Node, no npm, no Finder scripting and no Automation permission. The window design
/// comes from the bundled `appdmg.json`, the same file NotarizeDMG uses, so both apps make
/// identical DMG windows.
///
/// The DMG is built in a temporary work folder and only moved to the chosen output path
/// after it has been signed, notarized, stapled and verified (`publishOutput`).
struct DmgBuilder: @unchecked Sendable {
    let runner: any ProcessRunning
    nonisolated(unsafe) let fileManager: FileManager

    nonisolated init(
        runner: any ProcessRunning = ProcessRunner(),
        fileManager: FileManager = .default
    ) {
        self.runner = runner
        self.fileManager = fileManager
    }

    func createContext(for job: PackagingJob) throws -> DmgBuildContext {
        let base = fileManager.temporaryDirectory
            .appendingPathComponent("DMGBuildNotarize", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        return DmgBuildContext(
            workDirectory: base,
            compressedImageURL: base.appendingPathComponent(job.outputURL.lastPathComponent),
            finalOutputURL: job.outputURL
        )
    }

    func prepareOutput(_ outputURL: URL, replaceExisting: Bool) throws {
        guard outputURL.hasReachableDirectoryParent else {
            throw DmgBuilderError.outputDirectoryMissing(outputURL.deletingLastPathComponent().path)
        }

        guard fileManager.fileExists(atPath: outputURL.path) else { return }
        guard replaceExisting else {
            throw DmgBuilderError.outputAlreadyExists(outputURL.path)
        }
    }

    /// Fills in `appdmg.json` for the job and runs appdmg's steps, writing the DMG to
    /// `context.compressedImageURL`. Each step is logged as appdmg does
    /// (`[ 1/13] Looking for target…`); tool output is shown only when a tool fails.
    func buildDMG(
        job: PackagingJob,
        context: DmgBuildContext,
        templateURL: URL? = AppdmgBuilder.bundledTemplateURL,
        onOutput: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws {
        try clean(context: context)
        let invocation = try AppdmgBuilder.prepare(
            appURL: job.appInfo.url,
            title: job.volumeName,
            dmgURL: context.compressedImageURL,
            workDirectory: context.workDirectory,
            templateURL: templateURL
        )

        let runner = self.runner
        try await AppdmgBuilder.build(
            invocation,
            run: { executable, arguments in
                do {
                    let result = try await runner.run(.system(executable, arguments)) { _ in }
                    return (result.terminationStatus, result.combinedOutput)
                } catch ProcessRunnerError.nonZeroExit(let result) {
                    return (result.terminationStatus, result.combinedOutput)
                } catch {
                    return (-1, error.localizedDescription)
                }
            },
            log: onOutput,
            isCancelled: { Task.isCancelled }
        )
    }

    func verifyImage(_ dmgURL: URL, onOutput: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        try await runner.run(.system("/usr/bin/hdiutil", ["verify", dmgURL.path]), onOutput: onOutput)
    }

    func publishOutput(context: DmgBuildContext, replaceExisting: Bool) throws {
        guard context.finalOutputURL.hasReachableDirectoryParent else {
            throw DmgBuilderError.outputDirectoryMissing(context.finalOutputURL.deletingLastPathComponent().path)
        }

        guard fileManager.fileExists(atPath: context.finalOutputURL.path) else {
            try fileManager.moveItem(at: context.compressedImageURL, to: context.finalOutputURL)
            return
        }

        guard replaceExisting else {
            throw DmgBuilderError.outputAlreadyExists(context.finalOutputURL.path)
        }

        _ = try fileManager.replaceItemAt(
            context.finalOutputURL,
            withItemAt: context.compressedImageURL,
            backupItemName: nil,
            options: []
        )
    }

    func clean(context: DmgBuildContext) throws {
        if fileManager.fileExists(atPath: context.workDirectory.path) {
            try fileManager.removeItem(at: context.workDirectory)
        }
    }
}

enum DmgBuilderError: LocalizedError, Equatable {
    case outputDirectoryMissing(String)
    case outputAlreadyExists(String)

    var errorDescription: String? {
        switch self {
        case .outputDirectoryMissing(let path):
            return "The output directory does not exist: \(path)"
        case .outputAlreadyExists(let path):
            return "The output file already exists: \(path)"
        }
    }
}
