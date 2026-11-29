import Foundation

struct PackagingPipeline: @unchecked Sendable {
    let validator: AppValidator
    let dmgBuilder: DmgBuilder
    let signingClient: SigningClient
    let notaryClient: NotaryClient

    /// The ordered list of stages this pipeline executes.
    var stages: [PackagingStage] { PackagingStage.allCases }

    nonisolated init(
        runner: any ProcessRunning = ProcessRunner(),
        fileManager: FileManager = .default
    ) {
        self.validator = AppValidator(runner: runner)
        self.dmgBuilder = DmgBuilder(runner: runner, fileManager: fileManager)
        self.signingClient = SigningClient(runner: runner)
        self.notaryClient = NotaryClient(runner: runner)
    }

    func run(
        job: PackagingJob,
        onStage: @escaping @Sendable (PackagingStage) -> Void,
        print: @escaping @Sendable (String) -> Void
    ) async throws -> PackagingResult {
        let context = try dmgBuilder.createContext(for: job)
        var submissionID: String?

        do {
            onStage(.validateApp)
            print("Validating app bundle: \(job.appInfo.url.lastPathComponent)\n")
            _ = try await validator.validate(appURL: job.appInfo.url)
            print("App bundle is distribution-signed (\(job.appInfo.displayName) \(job.appInfo.shortVersion)).\n")

            onStage(.validateNotaryProfile)
            print("Validating notary Keychain profile \"\(job.notaryProfile)\"…\n")
            try await notaryClient.validateKeychainProfile(job.notaryProfile)
            print("Notary profile is valid.\n")

            onStage(.buildDMG)
            print("Building DMG \"\(job.volumeName)\" with the built-in appdmg…\n")
            try dmgBuilder.prepareOutput(job.outputURL, replaceExisting: job.replaceExistingOutput)
            try await dmgBuilder.buildDMG(job: job, context: context, onOutput: print)
            print("DMG built.\n")

            onStage(.signDMG)
            print("Signing DMG with identity \"\(job.signingIdentity.name)\"…\n")
            try await signingClient.signDMG(context.compressedImageURL, identity: job.signingIdentity)
            print("DMG signed.\n")

            onStage(.notarize)
            print("Submitting DMG to Apple notary service (this may take several minutes)…\n")
            let submission = try await notaryClient.submitAndWait(dmgURL: context.compressedImageURL, keychainProfile: job.notaryProfile)
            submissionID = submission.id
            print("Notarization accepted (submission ID: \(submission.id)).\n")

            onStage(.staple)
            print("Stapling notarization ticket to DMG…\n")
            try await notaryClient.staple(dmgURL: context.compressedImageURL)
            print("Ticket stapled.\n")

            onStage(.verify)
            print("Verifying stapled DMG…\n")
            try await notaryClient.validateStaple(dmgURL: context.compressedImageURL)
            try await dmgBuilder.verifyImage(context.compressedImageURL)
            print("Verification passed.\n")

            try dmgBuilder.publishOutput(context: context, replaceExisting: job.replaceExistingOutput)
            print("DMG written to: \(job.outputURL.path)\n")

            try? dmgBuilder.clean(context: context)
            return PackagingResult(outputURL: job.outputURL, notarizationID: submissionID)
        } catch {
            try? dmgBuilder.clean(context: context)
            throw error
        }
    }
}
