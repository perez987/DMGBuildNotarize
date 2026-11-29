import Foundation

/// Builds the DMG the way appdmg (LinusU/node-appdmg) does, natively in Swift: no Node,
/// no npm. `prepare` reads the window spec, `build` (AppdmgPipeline.swift) makes the DMG.
///
/// The window design lives in `appdmg.json`, bundled with the app
/// (Services/Appdmg/appdmg.json in the Xcode project), in appdmg's own format: window
/// size and position, icon size, icon positions, format and filesystem. It is the same
/// for every DMG; only two values change per app and are filled in here: `title` (the
/// volume name set in the main window) and the `path` of the `file` entry (the `.app`).
/// DMGBuildNotarize also draws the `background` itself: a transparent image with only a
/// grey arrow from the app icon to the Applications link (see `DMGWindowDesign`).
///
/// The arrow images go to the job's work folder, where the build also keeps its
/// temporary image; the caller removes `workDirectory` afterwards. The window layout is
/// written into the DMG's `.DS_Store` without scripting the Finder. The DMG is not code
/// signed here: the next step signs it with the identity set in Settings.
struct AppdmgBuilder {
    /// The parts of appdmg's specification that DMGBuildNotarize supports.
    struct Spec {
        struct Item {
            enum Kind: String { case file, link }
            var kind: Kind
            var path: String
            var name: String?
            var x: Int
            var y: Int

            /// The item's name inside the volume.
            var displayName: String {
                name ?? (path as NSString).lastPathComponent
            }
        }

        var title: String
        /// Absolute path of the 1x background picture; a `@2x` file next to it is joined
        /// into a Retina TIFF.
        var background: URL?
        /// RGB, 0…1.
        var backgroundColor: (Double, Double, Double)?
        var iconSize: Int
        var windowPosition: (x: Int, y: Int)?
        var windowSize: (width: Int, height: Int)?
        var format: String
        var filesystem: String
        var contents: [Item]
    }

    struct Invocation {
        let spec: Spec
        let dmgURL: URL
        let title: String
        let workDirectory: URL
    }

    enum BuildError: LocalizedError {
        case templateMissing
        case templateInvalid(String)

        var errorDescription: String? {
            switch self {
            case .templateMissing:
                return "appdmg.json is missing from the app bundle."
            case .templateInvalid(let reason):
                return "appdmg.json is not valid: \(reason)"
            }
        }
    }

    /// The alias to the background picture (see `MacAlias`) cannot hold longer volume names:
    /// https://github.com/LinusU/node-alias/issues/7
    static let maxTitleLength = 27

    nonisolated static var bundledTemplateURL: URL? {
        Bundle.main.url(forResource: "appdmg", withExtension: "json")
    }

    /// Fills in the bundled spec for one app. `title` is the volume name chosen in the
    /// main window (already cut to `maxTitleLength`); `dmgURL` is where `build` writes
    /// the DMG; `workDirectory` (created here, removed by the caller) holds the arrow
    /// images and the temporary image.
    static func prepare(
        appURL: URL,
        title requestedTitle: String,
        dmgURL: URL,
        workDirectory work: URL,
        templateURL: URL? = bundledTemplateURL
    ) throws -> Invocation {
        guard let templateURL, let data = try? Data(contentsOf: templateURL)
        else {
            throw BuildError.templateMissing
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw BuildError.templateInvalid(error.localizedDescription)
        }
        guard var spec = parsed as? [String: Any] else {
            throw BuildError.templateInvalid("the top level is not an object")
        }

        let title = String(requestedTitle.prefix(maxTitleLength))
        spec["title"] = title

        // The .app goes into the first `file` entry (added if the template has none).
        var contents = spec["contents"] as? [[String: Any]] ?? []
        if let index = contents.firstIndex(where: {
            $0["type"] as? String == "file"
        }) {
            contents[index]["path"] = appURL.path
        } else {
            contents.insert(
                [
                    "x": DMGWindowDesign.defaultLayout.appX,
                    "y": DMGWindowDesign.defaultLayout.appY,
                    "type": "file",
                    "path": appURL.path,
                ],
                at: 0
            )
        }
        spec["contents"] = contents

        let layout = layout(from: spec)
        do {
            try FileManager.default.createDirectory(
                at: work,
                withIntermediateDirectories: true
            )

            // The spec's `background` names the picture; DMGBuildNotarize draws the
            // arrow in it.
            var backgroundURL: URL?
            if let background = spec["background"] as? String,
                !background.isEmpty
            {
                let baseName = URL(fileURLWithPath: background)
                    .deletingPathExtension().lastPathComponent
                let url = work.appendingPathComponent("\(baseName).png")
                try DMGWindowDesign.writeArrowPNGs(layout: layout, to: url)
                backgroundURL = url
            }

            return Invocation(
                spec: try parsedSpec(spec, background: backgroundURL),
                dmgURL: dmgURL,
                title: title,
                workDirectory: work
            )
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    /// Checks the filled-in spec the way appdmg's JSON schema does, for the keys used here.
    private static func parsedSpec(_ spec: [String: Any], background: URL?)
        throws -> Spec
    {
        func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }

        let items: [Spec.Item] = try
            (spec["contents"] as? [[String: Any]] ?? []).enumerated().map {
                index,
                entry in
                guard let kindName = entry["type"] as? String,
                    let kind = Spec.Item.Kind(rawValue: kindName)
                else {
                    throw BuildError.templateInvalid(
                        "contents[\(index)].type must be \"file\" or \"link\""
                    )
                }
                guard let path = entry["path"] as? String, !path.isEmpty else {
                    throw BuildError.templateInvalid(
                        "contents[\(index)].path is missing"
                    )
                }
                guard let x = int(entry["x"]), let y = int(entry["y"]) else {
                    throw BuildError.templateInvalid(
                        "contents[\(index)] needs x and y"
                    )
                }
                return Spec.Item(
                    kind: kind,
                    path: path,
                    name: entry["name"] as? String,
                    x: x,
                    y: y
                )
            }

        let window = spec["window"] as? [String: Any]
        let position = window?["position"] as? [String: Any]
        let size = window?["size"] as? [String: Any]
        let format = spec["format"] as? String ?? "UDZO"
        let filesystem = spec["filesystem"] as? String ?? "HFS+"
        guard
            ["UDRW", "UDRO", "UDCO", "UDZO", "UDBZ", "ULFO", "ULMO"].contains(
                format
            )
        else {
            throw BuildError.templateInvalid(
                "format \(format) is not supported"
            )
        }
        guard ["HFS+", "APFS"].contains(filesystem) else {
            throw BuildError.templateInvalid(
                "filesystem \(filesystem) is not supported"
            )
        }

        return Spec(
            title: spec["title"] as? String ?? "",
            background: background,
            backgroundColor: (spec["background-color"] as? String).flatMap(
                rgbColor
            ),
            iconSize: int(spec["icon-size"]) ?? 80,
            windowPosition: position.flatMap { p in
                int(p["x"]).flatMap { x in int(p["y"]).map { (x, $0) } }
            },
            windowSize: size.flatMap { s in
                int(s["width"]).flatMap { w in int(s["height"]).map { (w, $0) }
                }
            },
            format: format,
            filesystem: filesystem,
            contents: items
        )
    }

    /// `#rgb` or `#rrggbb`.
    private nonisolated static func rgbColor(_ text: String) -> (Double, Double, Double)? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else {
            return nil
        }
        return (
            Double(value >> 16 & 0xFF) / 255, Double(value >> 8 & 0xFF) / 255,
            Double(value & 0xFF) / 255
        )
    }

    /// Window and icon geometry from the spec, for drawing the arrow.
    private static func layout(from spec: [String: Any])
        -> DMGWindowDesign.Layout
    {
        var layout = DMGWindowDesign.defaultLayout
        if let size = (spec["window"] as? [String: Any])?["size"]
            as? [String: Any]
        {
            layout.windowWidth = size["width"] as? Int ?? layout.windowWidth
            layout.windowHeight = size["height"] as? Int ?? layout.windowHeight
        }
        layout.iconSize = spec["icon-size"] as? Int ?? layout.iconSize

        let contents = spec["contents"] as? [[String: Any]] ?? []
        if let app = contents.first(where: { $0["type"] as? String == "file" })
        {
            layout.appX = app["x"] as? Int ?? layout.appX
            layout.appY = app["y"] as? Int ?? layout.appY
        }
        if let link = contents.first(where: { $0["type"] as? String == "link" })
        {
            layout.applicationsX = link["x"] as? Int ?? layout.applicationsX
            layout.applicationsY = link["y"] as? Int ?? layout.applicationsY
        }
        return layout
    }
}
