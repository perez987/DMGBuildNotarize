import XCTest

@testable import DMGBuildNotarize

@MainActor
final class DMGBuildNotarizeTests: XCTestCase {
    func testAppNeedsNoFinderAutomation() {
        XCTAssertNil(
            Bundle.main.object(
                forInfoDictionaryKey: "NSAppleEventsUsageDescription"
            )
        )
    }

    func testAppBundleInfoLoadsRequiredMetadata() throws {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )

        let info = try AppBundleInfo.load(from: appURL)

        XCTAssertEqual(info.displayName, "Fixture App")
        XCTAssertEqual(info.bundleIdentifier, "com.example.fixture")
        XCTAssertEqual(info.shortVersion, "1.2.3")
        XCTAssertEqual(info.defaultOutputFileName, "Fixture App-1.2.3.dmg")
    }

    func testFileAndVolumeNamesAreSanitized() {
        XCTAssertEqual("Bad/Name:1".sanitizedFileComponent, "Bad-Name-1")
        XCTAssertEqual(
            "Bad/Name:1".sanitizedVolumeName(defaultValue: "Installer"),
            "Bad Name 1"
        )
        XCTAssertEqual(
            "///".sanitizedVolumeName(defaultValue: "Installer"),
            "Installer"
        )
    }

    func testSigningIdentityParserFiltersDeveloperIDApplicationIdentities() {
        let output = """
              1) ABCDEF1234567890 "Developer ID Application: Example Co (TEAMID)"
              2) 1111111111111111 "Apple Development: Example Co (TEAMID)"
                 2 valid identities found
            """

        let identities = SigningClient.parseDeveloperIDApplicationIdentities(
            output
        )

        XCTAssertEqual(
            identities,
            [
                SigningIdentity(
                    hash: "ABCDEF1234567890",
                    name: "Developer ID Application: Example Co (TEAMID)"
                )
            ]
        )
    }

    func testSigningIdentityExtractsTeamID() {
        XCTAssertEqual(
            SigningIdentity.extractTeamID(
                from: "Developer ID Application: Example Co (TEAMID1234)"
            ),
            "TEAMID1234"
        )
        XCTAssertNil(
            SigningIdentity.extractTeamID(
                from: "Developer ID Application: Example Co"
            )
        )
    }

    func testDistributionReadySignatureDetection() {
        XCTAssertTrue(
            AppValidator.isDistributionReadySignature(
                "Authority=Developer ID Application: Example Co (TEAMID)"
            )
        )
        XCTAssertFalse(
            AppValidator.isDistributionReadySignature(
                "Authority=Apple Development: Example Co (TEAMID)"
            )
        )
    }

    func testAppValidationLogsConciseSummaryInsteadOfToolOutput() async throws {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let runner = MockProcessRunner(results: [
            ProcessResult(
                command: .system("/usr/bin/codesign", ["--verify"]),
                terminationStatus: 0,
                standardOutput: "codesign verbose output",
                standardError: ""
            ),
            ProcessResult(
                command: .system("/usr/bin/codesign", ["-dv"]),
                terminationStatus: 0,
                standardOutput: "",
                standardError: """
                    Executable=/Applications/Fixture App.app/Contents/MacOS/Fixture App
                    Authority=Developer ID Application: Example Co (TEAMID)
                    """
            ),
            ProcessResult(
                command: .system("/usr/sbin/spctl", ["-a"]),
                terminationStatus: 0,
                standardOutput: "",
                standardError: """
                    /Applications/Fixture App.app: accepted
                    source=Notarized Developer ID
                    """
            ),
        ])
        let validator = AppValidator(runner: runner)
        var logged = ""

        _ = try await validator.validate(appURL: appURL) { text in
            logged.append(text)
        }

        XCTAssertTrue(logged.contains("Checking code signature…"))
        XCTAssertTrue(logged.contains("Reading signing certificate details…"))
        XCTAssertTrue(logged.contains("Checking Gatekeeper acceptance…"))
        XCTAssertTrue(logged.contains("App check summary:"))
        XCTAssertTrue(
            logged.contains(
                "Signing: Developer ID Application: Example Co (TEAMID)"
            )
        )
        XCTAssertTrue(
            logged.contains(
                "Gatekeeper: /Applications/Fixture App.app: accepted"
            )
        )
        XCTAssertFalse(logged.contains("codesign verbose output"))
        XCTAssertFalse(logged.contains("source=Notarized Developer ID"))
    }

    func testNotarySubmissionParsing() throws {
        let submission = try NotaryClient.parseSubmission(
            """
            {"id":"1234","status":"Accepted","message":null}
            """
        )

        XCTAssertEqual(
            submission,
            NotarySubmission(id: "1234", status: "Accepted", message: nil)
        )
    }

    func testMissingNotaryProfileErrorIsActionable() {
        let result = ProcessResult(
            command: .system("/usr/bin/xcrun", ["notarytool", "submit"]),
            terminationStatus: 69,
            standardOutput: "",
            standardError: """
                Error: No Keychain password item found for profile: DeveloperID

                Run 'notarytool store-credentials' to create another credential profile.
                """
        )

        let error = NotaryClient.normalizedError(
            from: ProcessRunnerError.nonZeroExit(result),
            keychainProfile: "DeveloperID"
        )

        XCTAssertEqual(
            error as? NotaryError,
            .missingKeychainProfile("DeveloperID")
        )
        XCTAssertTrue(
            error.localizedDescription.contains(
                "Create or validate the profile"
            )
        )
        XCTAssertTrue(
            error.localizedDescription.contains(
                "xcrun notarytool store-credentials 'DeveloperID' --validate"
            )
        )
    }

    func testCredentialSetupBuildsAPIKeyArguments() throws {
        let request = NotaryCredentialSetupRequest(
            profileName: "DeveloperID",
            authentication: .appStoreConnectAPIKey(
                privateKeyPath: "/Users/james/AuthKey_ABC123.p8",
                keyID: "ABC123",
                issuerID: "11111111-2222-3333-4444-555555555555"
            )
        )

        XCTAssertEqual(
            try CredentialSetupService.storeCredentialsArguments(for: request),
            [
                "notarytool",
                "store-credentials",
                "DeveloperID",
                "--validate",
                "--key",
                "/Users/james/AuthKey_ABC123.p8",
                "--key-id",
                "ABC123",
                "--issuer",
                "11111111-2222-3333-4444-555555555555",
            ]
        )
    }

    func testCredentialSetupBuildsAppleIDArguments() throws {
        let request = NotaryCredentialSetupRequest(
            profileName: "DeveloperID",
            authentication: .appleID(
                appleID: "developer@example.com",
                teamID: "TEAMID1234",
                appSpecificPassword: "app-specific-password"
            )
        )

        XCTAssertEqual(
            try CredentialSetupService.storeCredentialsArguments(for: request),
            [
                "notarytool",
                "store-credentials",
                "DeveloperID",
                "--validate",
                "--apple-id",
                "developer@example.com",
                "--team-id",
                "TEAMID1234",
                "--password",
                "app-specific-password",
            ]
        )
    }

    func testCredentialSetupRemovesNewlinesFromAppSpecificPassword() throws {
        let request = NotaryCredentialSetupRequest(
            profileName: "DeveloperID",
            authentication: .appleID(
                appleID: "developer@example.com",
                teamID: "TEAMID1234",
                appSpecificPassword: "abcd-efgh\n-ijkl\r\n-mnop\n"
            )
        )

        let arguments = try CredentialSetupService.storeCredentialsArguments(
            for: request
        )

        XCTAssertEqual(arguments.last, "abcd-efgh-ijkl-mnop")
    }

    func testCredentialSetupUsesProcessRunner() async throws {
        let runner = MockProcessRunner()
        let service = CredentialSetupService(runner: runner)
        let request = NotaryCredentialSetupRequest(
            profileName: "DeveloperID",
            authentication: .appleID(
                appleID: "developer@example.com",
                teamID: "TEAMID1234",
                appSpecificPassword: "app-specific-password"
            )
        )

        let result = try await service.storeCredentials(request)

        XCTAssertEqual(
            result,
            CredentialSetupResult(profileName: "DeveloperID")
        )
        XCTAssertEqual(runner.commands.count, 1)
        XCTAssertEqual(runner.commands[0].executableURL.path, "/usr/bin/xcrun")
        XCTAssertEqual(
            runner.commands[0].arguments,
            [
                "notarytool",
                "store-credentials",
                "DeveloperID",
                "--validate",
                "--apple-id",
                "developer@example.com",
                "--team-id",
                "TEAMID1234",
                "--password",
                "app-specific-password",
            ]
        )
        XCTAssertEqual(runner.commands[0].timeout, 300)
    }

    func testCredentialSetupFailureDoesNotExposeAppSpecificPassword()
        async throws
    {
        let password = "abcd-efgh-ijkl-mnop"
        let command = ProcessCommand.system(
            "/usr/bin/xcrun",
            [
                "notarytool",
                "store-credentials",
                "DeveloperID",
                "--validate",
                "--apple-id",
                "developer@example.com",
                "--team-id",
                "TEAMID1234",
                "--password",
                password,
            ]
        )
        let result = ProcessResult(
            command: command,
            terminationStatus: 69,
            standardOutput: "",
            standardError: "Invalid credentials."
        )
        let runner = MockProcessRunner(
            error: ProcessRunnerError.nonZeroExit(result)
        )
        let service = CredentialSetupService(runner: runner)
        let request = NotaryCredentialSetupRequest(
            profileName: "DeveloperID",
            authentication: .appleID(
                appleID: "developer@example.com",
                teamID: "TEAMID1234",
                appSpecificPassword: password
            )
        )

        do {
            _ = try await service.storeCredentials(request)
            XCTFail("Expected credential setup to fail.")
        } catch {
            XCTAssertTrue(
                error.localizedDescription.contains("Invalid credentials.")
            )
            XCTAssertFalse(error.localizedDescription.contains(password))
        }
    }

    @MainActor
    func testControllerRequiresSuccessfulValidationBeforeBuild() throws {
        let settings = makeSettings()
        let controller = PackagingController(settings: settings)
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let info = try AppBundleInfo.load(from: appURL)

        controller.selectedAppInfo = info
        controller.outputURL = temporaryDirectory().appendingPathComponent(
            "Fixture.dmg"
        )

        XCTAssertFalse(controller.canBuild)

        controller.validationReport = ValidationReport(
            appInfo: info,
            codeSignSummary: "",
            gatekeeperSummary: "",
            checkedAt: Date()
        )
        XCTAssertTrue(controller.canBuild)

        controller.isInspectingApp = true
        XCTAssertFalse(controller.canBuild)
    }

    func testNotaryProfileValidationUsesHistoryCommand() async throws {
        let runner = MockProcessRunner()
        let client = NotaryClient(runner: runner)

        try await client.validateKeychainProfile("DeveloperID")

        XCTAssertEqual(runner.commands.count, 1)
        XCTAssertEqual(runner.commands[0].executableURL.path, "/usr/bin/xcrun")
        XCTAssertEqual(
            runner.commands[0].arguments,
            [
                "notarytool", "history", "--keychain-profile", "DeveloperID",
                "--output-format", "json",
            ]
        )
        XCTAssertEqual(runner.commands[0].timeout, 60)
    }

    func testNotaryProfileValidationRunsBeforeDmgWork() {
        let stages = PackagingStage.allCases

        XCTAssertLessThan(
            stages.firstIndex(of: .validateNotaryProfile)!,
            stages.firstIndex(of: .buildDMG)!
        )
    }

    func testPipelineBuildsDmgInOneStage() {
        XCTAssertEqual(
            PackagingPipeline(runner: MockProcessRunner()).stages,
            [
                .validateApp, .validateNotaryProfile, .buildDMG, .signDMG,
                .notarize, .staple, .verify,
            ]
        )
    }

    func testAppdmgPrepareFillsBundledTemplate() throws {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let work = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let dmgURL = work.appendingPathComponent("Fixture.dmg")

        let invocation = try AppdmgBuilder.prepare(
            appURL: appURL,
            title: "A volume name that is far too long to fit",
            dmgURL: dmgURL,
            workDirectory: work
        )
        let spec = invocation.spec

        XCTAssertEqual(invocation.dmgURL, dmgURL)
        XCTAssertEqual(spec.title, "A volume name that is far t")
        XCTAssertEqual(spec.title.count, AppdmgBuilder.maxTitleLength)
        XCTAssertEqual(spec.iconSize, 128)
        XCTAssertEqual(spec.format, "ULFO")
        XCTAssertEqual(spec.filesystem, "APFS")
        XCTAssertEqual(spec.windowSize?.width, 600)
        XCTAssertEqual(spec.windowSize?.height, 320)
        XCTAssertEqual(spec.contents.count, 2)
        XCTAssertEqual(spec.contents[0].kind, .file)
        XCTAssertEqual(spec.contents[0].path, appURL.path)
        XCTAssertEqual(spec.contents[0].displayName, "Fixture.app")
        XCTAssertEqual(spec.contents[1].kind, .link)
        XCTAssertEqual(spec.contents[1].path, "/Applications")

        // The arrow is drawn at 1x and 2x next to each other in the work folder.
        let background = try XCTUnwrap(spec.background)
        XCTAssertEqual(background.deletingLastPathComponent(), work)
        XCTAssertTrue(FileManager.default.fileExists(atPath: background.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: work.appendingPathComponent("background@2x.png").path
            )
        )
    }

    func testBundledTemplateMatchesDefaultArrowLayout() throws {
        let url = try XCTUnwrap(AppdmgBuilder.bundledTemplateURL)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url))
                as? [String: Any]
        )
        let layout = DMGWindowDesign.defaultLayout
        let size = (json["window"] as? [String: Any])?["size"] as? [String: Int]
        XCTAssertEqual(size?["width"], layout.windowWidth)
        XCTAssertEqual(size?["height"], layout.windowHeight)
        XCTAssertEqual(json["icon-size"] as? Int, layout.iconSize)
        let contents = try XCTUnwrap(json["contents"] as? [[String: Any]])
        XCTAssertEqual(contents[0]["x"] as? Int, layout.appX)
        XCTAssertEqual(contents[0]["y"] as? Int, layout.appY)
        XCTAssertEqual(contents[1]["x"] as? Int, layout.applicationsX)
        XCTAssertEqual(contents[1]["y"] as? Int, layout.applicationsY)
    }

    func testDSStoreWriterWritesBud1Store() throws {
        let folder = temporaryDirectory()
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(".DS_Store")

        var store = DSStoreWriter()
        store.iconSize = 128
        store.setIconPosition(name: "Fixture.app", x: 150, y: 105)
        store.setIconPosition(name: "Applications", x: 450, y: 105)
        try store.write(to: url)

        let data = try Data(contentsOf: url)
        XCTAssertEqual(Array(data.prefix(8)), [0, 0, 0, 1, 66, 117, 100, 49])
        XCTAssertNotNil(data.range(of: Data("Iloc".utf8)))
        XCTAssertNotNil(data.range(of: Data("icvp".utf8)))
    }

    /// Builds a real DMG from a fixture app with hdiutil (no notarization).
    func testBuildDmgCreatesStyledImage() async throws {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let info = try AppBundleInfo.load(from: appURL)
        let job = PackagingJob(
            appInfo: info,
            outputURL: temporaryDirectory().appendingPathComponent(
                "Fixture.dmg"
            ),
            volumeName: info.defaultVolumeName,
            signingIdentity: SigningIdentity(
                hash: "ABC",
                name: "Developer ID Application: Example"
            ),
            notaryProfile: "DeveloperID",
            replaceExistingOutput: false
        )
        let builder = DmgBuilder(runner: ProcessRunner())
        let context = try builder.createContext(for: job)
        defer { try? builder.clean(context: context) }

        let log = LogRecorder()
        try await builder.buildDMG(job: job, context: context) {
            log.append($0)
        }

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: context.compressedImageURL.path
            )
        )
        XCTAssertTrue(log.text.contains("[13/13] Finalizing image"))
        let imageInfo = try await ProcessRunner().run(
            .system(
                "/usr/bin/hdiutil",
                ["imageinfo", context.compressedImageURL.path]
            )
        )
        XCTAssertTrue(imageInfo.standardOutput.contains("ULFO"))
    }

    func testDmgContextUsesTemporaryCompressedOutputBeforeFinalPublish() throws
    {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let info = try AppBundleInfo.load(from: appURL)
        let finalOutputURL = temporaryDirectory().appendingPathComponent(
            "Fixture Final.dmg"
        )
        let job = PackagingJob(
            appInfo: info,
            outputURL: finalOutputURL,
            volumeName: info.defaultVolumeName,
            signingIdentity: SigningIdentity(
                hash: "ABC",
                name: "Developer ID Application: Example"
            ),
            notaryProfile: "DeveloperID",
            replaceExistingOutput: false
        )
        let builder = DmgBuilder(runner: MockProcessRunner())

        let context = try builder.createContext(for: job)

        XCTAssertEqual(context.finalOutputURL, finalOutputURL)
        XCTAssertEqual(
            context.compressedImageURL.lastPathComponent,
            finalOutputURL.lastPathComponent
        )
        XCTAssertTrue(
            context.compressedImageURL.path.hasPrefix(
                context.workDirectory.path
            )
        )
        XCTAssertNotEqual(context.compressedImageURL, finalOutputURL)
        try? builder.clean(context: context)
    }

    func testPrepareOutputAllowsReplacementWithoutRemovingExistingOutput()
        throws
    {
        let builder = DmgBuilder(runner: MockProcessRunner())
        let outputURL = temporaryDirectory().appendingPathComponent(
            "Fixture.dmg"
        )
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try "existing".write(to: outputURL, atomically: true, encoding: .utf8)

        try builder.prepareOutput(outputURL, replaceExisting: true)

        XCTAssertEqual(
            try String(contentsOf: outputURL, encoding: .utf8),
            "existing"
        )
    }

    func testPublishOutputMovesTemporaryDmgToFinalOutput() throws {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let info = try AppBundleInfo.load(from: appURL)
        let finalOutputURL = temporaryDirectory().appendingPathComponent(
            "Fixture.dmg"
        )
        let job = PackagingJob(
            appInfo: info,
            outputURL: finalOutputURL,
            volumeName: info.defaultVolumeName,
            signingIdentity: SigningIdentity(
                hash: "ABC",
                name: "Developer ID Application: Example"
            ),
            notaryProfile: "DeveloperID",
            replaceExistingOutput: false
        )
        let builder = DmgBuilder(runner: MockProcessRunner())
        let context = try builder.createContext(for: job)
        try FileManager.default.createDirectory(
            at: context.compressedImageURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: finalOutputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try "temporary dmg".write(
            to: context.compressedImageURL,
            atomically: true,
            encoding: .utf8
        )

        try builder.publishOutput(context: context, replaceExisting: false)

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: context.compressedImageURL.path
            )
        )
        XCTAssertEqual(
            try String(contentsOf: finalOutputURL, encoding: .utf8),
            "temporary dmg"
        )
        try? builder.clean(context: context)
    }

    func testPublishOutputReplacesExistingFinalOutputAtTheEnd() throws {
        let appURL = try makeFixtureApp(
            displayName: "Fixture App",
            version: "1.2.3"
        )
        let info = try AppBundleInfo.load(from: appURL)
        let finalOutputURL = temporaryDirectory().appendingPathComponent(
            "Fixture.dmg"
        )
        let job = PackagingJob(
            appInfo: info,
            outputURL: finalOutputURL,
            volumeName: info.defaultVolumeName,
            signingIdentity: SigningIdentity(
                hash: "ABC",
                name: "Developer ID Application: Example"
            ),
            notaryProfile: "DeveloperID",
            replaceExistingOutput: true
        )
        let builder = DmgBuilder(runner: MockProcessRunner())
        let context = try builder.createContext(for: job)
        try FileManager.default.createDirectory(
            at: context.compressedImageURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: finalOutputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try "old dmg".write(
            to: finalOutputURL,
            atomically: true,
            encoding: .utf8
        )
        try "new dmg".write(
            to: context.compressedImageURL,
            atomically: true,
            encoding: .utf8
        )

        try builder.publishOutput(context: context, replaceExisting: true)

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: context.compressedImageURL.path
            )
        )
        XCTAssertEqual(
            try String(contentsOf: finalOutputURL, encoding: .utf8),
            "new dmg"
        )
        try? builder.clean(context: context)
    }

    func testProgressLogViewRenderStateShowsSuccessInlineWithoutPlaceholder() {
        let view = ProgressLogView(
            logText: "",
            errorMessage: nil,
            credentialSetupProfileName: nil,
            result: PackagingResult(
                outputURL: URL(fileURLWithPath: "/tmp/Fixture App.dmg"),
                notarizationID: "1234"
            ),
            onCreateCredentialProfile: {}
        )

        XCTAssertEqual(
            view.renderState,
            ProgressLogView.RenderState(
                bodyText: nil,
                showsPlaceholder: false,
                warningMessage: nil,
                successPath: "/tmp/Fixture App.dmg"
            )
        )
    }

    private func makeFixtureApp(displayName: String, version: String) throws
        -> URL
    {
        let root = temporaryDirectory()
        let appURL = root.appendingPathComponent(
            "Fixture.app",
            isDirectory: true
        )
        let contentsURL = appURL.appendingPathComponent(
            "Contents",
            isDirectory: true
        )
        let macOSURL = contentsURL.appendingPathComponent(
            "MacOS",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: macOSURL,
            withIntermediateDirectories: true
        )

        let plist: [String: String] = [
            "CFBundleName": "Fixture",
            "CFBundleDisplayName": displayName,
            "CFBundleIdentifier": "com.example.fixture",
            "CFBundleExecutable": "Fixture",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "42",
        ]

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(
            to: contentsURL.appendingPathComponent("Info.plist")
        )

        let executableURL = macOSURL.appendingPathComponent("Fixture")
        try "#!/bin/sh\nexit 0\n".write(
            to: executableURL,
            atomically: true,
            encoding: .utf8
        )
        chmod(executableURL.path, 0o755)

        return appURL
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DMGBuildNotarizeTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    @MainActor
    private func makeSettings() -> AppSettings {
        let suiteName = "DMGBuildNotarizeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let settings = AppSettings(
            defaults: defaults,
            signingClient: SigningClient(runner: MockProcessRunner())
        )
        let identity = SigningIdentity(
            hash: "ABCDEF1234567890",
            name: "Developer ID Application: Example Co (TEAMID1234)"
        )
        settings.signingIdentities = [identity]
        settings.signingIdentityHash = identity.hash
        settings.notaryProfile = "DeveloperID"
        return settings
    }
}

private final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ""

    func append(_ text: String) { lock.withLock { storage += text } }
    var text: String { lock.withLock { storage } }
}

private final class MockProcessRunner: ProcessRunning, @unchecked Sendable {
    private(set) var commands: [ProcessCommand] = []
    var result: ProcessResult?
    var results: [ProcessResult]
    var error: Error?

    init(
        result: ProcessResult? = nil,
        results: [ProcessResult] = [],
        error: Error? = nil
    ) {
        self.result = result
        self.results = results
        self.error = error
    }

    func run(
        _ command: ProcessCommand,
        onOutput: @escaping @Sendable (String) -> Void
    ) async throws -> ProcessResult {
        commands.append(command)

        if let error {
            throw error
        }

        if !results.isEmpty {
            return results.removeFirst()
        }

        return result
            ?? ProcessResult(
                command: command,
                terminationStatus: 0,
                standardOutput: "",
                standardError: ""
            )
    }
}
