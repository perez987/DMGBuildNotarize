import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Design of the DMG window (see `AppdmgBuilder`).
///
/// The window has no background picture of its own: the "background" is a fully
/// transparent image that holds only a grey arrow from the app icon to the Applications
/// link. The Finder draws a white window behind a background picture, in Light and Dark
/// mode alike; the mid grey arrow reads well on it. Same design as NotarizeDMG and Icns
/// creator's `Scripts/dmg-arrow.swift`.
///
/// Window size, icon size and icon positions come from the bundled `appdmg.json`, so the
/// arrow always joins the icons where the build places them.
enum DMGWindowDesign {
    /// Layout in points; icon x/y are icon centres measured from the top left of the
    /// window content, as in appdmg's `contents`.
    struct Layout: Equatable {
        var windowWidth: Int
        var windowHeight: Int
        var iconSize: Int
        var appX: Int
        var appY: Int
        var applicationsX: Int
        var applicationsY: Int

        /// The arrow image covers only the window down to just below the icons
        /// (lowest icon centre + 60 points), so it never makes the window scroll.
        var arrowImageHeight: Int {
            min(windowHeight, max(appY, applicationsY) + 60)
        }
    }

    /// Matches the bundled `appdmg.json`; used for any value missing from it.
    static let defaultLayout = Layout(
        windowWidth: 600,
        windowHeight: 320,
        iconSize: 128,
        appX: 150,
        appY: 105,
        applicationsX: 450,
        applicationsY: 105
    )

    private static let arrowLineWidth: CGFloat = 7
    private static let arrowHeadLength: CGFloat = 22

    /// Draws the transparent arrow image at `scale` (1 or 2).
    static func arrowImage(layout: Layout, scale: Int) throws -> CGImage {
        let width = CGFloat(layout.windowWidth)
        let height = CGFloat(layout.arrowImageHeight)
        guard
            width > 0, height > 0,
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil,
                width: layout.windowWidth * scale,
                height: layout.arrowImageHeight * scale,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw CocoaError(.fileWriteUnknown)
        }

        // Work in points with the origin at the top left, as the icons are placed.
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        // From the app icon towards the Applications link, stopping short of both icons.
        let start = CGPoint(x: CGFloat(layout.appX), y: CGFloat(layout.appY))
        let end = CGPoint(
            x: CGFloat(layout.applicationsX),
            y: CGFloat(layout.applicationsY)
        )
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = (dx * dx + dy * dy).squareRoot()
        let gap = CGFloat(layout.iconSize / 2 + 30)

        if distance > 2 * gap + arrowHeadLength {
            let ux = dx / distance
            let uy = dy / distance
            let from = CGPoint(x: start.x + ux * gap, y: start.y + uy * gap)
            let tip = CGPoint(x: end.x - ux * gap, y: end.y - uy * gap)
            let head = arrowHeadLength * 0.75
            // Back along the line, then out to either side.
            let back = CGPoint(x: tip.x - ux * head, y: tip.y - uy * head)

            let path = CGMutablePath()
            path.move(to: from)
            path.addLine(to: tip)
            path.move(to: CGPoint(x: back.x + uy * head, y: back.y - ux * head))
            path.addLine(to: tip)
            path.addLine(
                to: CGPoint(x: back.x - uy * head, y: back.y + ux * head)
            )

            ctx.setStrokeColor(
                CGColor(srgbRed: 0.55, green: 0.55, blue: 0.57, alpha: 1)
            )  // ≈ systemGray
            ctx.setLineWidth(arrowLineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()
        }

        guard let image = ctx.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return image
    }

    /// Writes the arrow as `url` (1x) and, next to it, the same name with `@2x` (2x).
    /// The build picks up the @2x file and joins both into a Retina TIFF.
    static func writeArrowPNGs(layout: Layout, to url: URL) throws {
        let base = url.deletingPathExtension().lastPathComponent
        let url2x = url.deletingLastPathComponent().appendingPathComponent(
            "\(base)@2x.png"
        )
        try writePNG(arrowImage(layout: layout, scale: 1), scale: 1, to: url)
        try writePNG(arrowImage(layout: layout, scale: 2), scale: 2, to: url2x)
    }

    private static func writePNG(_ image: CGImage, scale: Int, to url: URL)
        throws
    {
        guard
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        // DPI tells the Finder the @2x image is Retina, not twice as large.
        let dpi = 72 * scale
        CGImageDestinationAddImage(
            dest,
            image,
            [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
                as CFDictionary
        )
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
