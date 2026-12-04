// Command-line front end to the app's own appdmg port, used by release.sh to build the
// DMGBuildNotarize release DMG with the same code and the same window design
// (Services/Appdmg/appdmg.json) as the DMGs the app makes. No Node, no npm.
//
// release.sh compiles it together with Xcode-project/DMGBuildNotarize/Services/Appdmg/*.swift:
//   swiftc -parse-as-library -default-isolation MainActor -o make-dmg \
//     Scripts/make-dmg.swift Xcode-project/DMGBuildNotarize/Services/Appdmg/*.swift
//
// Usage: make-dmg <appdmg.json> <App.app> <volume title> <out.dmg> <work folder>
// The DMG is not signed here; release.sh signs and notarizes it afterwards.

import Foundation

@main
struct MakeDMG {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count == 6 else {
            fail("usage: make-dmg <appdmg.json> <App.app> <volume title> <out.dmg> <work folder>")
        }
        let template = URL(fileURLWithPath: args[1])
        let app = URL(fileURLWithPath: args[2])
        let dmg = URL(fileURLWithPath: args[4])
        let work = URL(fileURLWithPath: args[5])
        do {
            let invocation = try AppdmgBuilder.prepare(
                appURL: app,
                title: args[3],
                dmgURL: dmg,
                workDirectory: work,
                templateURL: template
            )
            defer { try? FileManager.default.removeItem(at: work) }
            try await AppdmgBuilder.build(
                invocation,
                run: runTool,
                log: { print($0, terminator: "") },
                isCancelled: { false }
            )
        } catch {
            fail("make-dmg: \(error.localizedDescription)")
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    /// Runs a tool and returns its exit code and its combined stdout and stderr.
    static func runTool(_ executable: String, _ arguments: [String]) async -> (
        exitCode: Int32, output: String
    ) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                return (127, "\(executable): \(error.localizedDescription)")
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }
}
