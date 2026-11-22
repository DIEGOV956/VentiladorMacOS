import AppKit
import CoreGraphics
import CoreImage

func generateDMGBackground(outputPath: String) throws {
    let width: CGFloat = 660
    let height: CGFloat = 400
    let scale: CGFloat = 2.0

    let pxWidth = Int(width * scale)
    let pxHeight = Int(height * scale)

    guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB) else {
        fatalError("Failed to create color space")
    }

    // 1. Create transparent context for the gradient aura
    guard let auraCtx = CGContext(
        data: nil,
        width: pxWidth,
        height: pxHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create aura context")
    }

    // App Icon center coordinates (in points)
    let iconCenter = CGPoint(x: 180, y: 195)

    // Convert points to pixel space for drawing in auraCtx
    func ptToPx(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x * scale, y: (height - pt.y) * scale)
    }

    // Vibrant multicolor glow spots (matching Gemini / modern Apple style)
    // Coral, Orange, Yellow, Green, Cyan, Electric Blue, Violet, Magenta
    struct GlowSpot {
        let color: CGColor
        let offset: CGPoint // offset in points from iconCenter
        let radius: CGFloat // radius in points
    }

    let spots: [GlowSpot] = [
        // Top-Left: Warm Coral / Tangerine
        GlowSpot(color: CGColor(red: 1.0, green: 0.42, blue: 0.18, alpha: 0.70), offset: CGPoint(x: -38, y: -32), radius: 75),
        // Top-Center: Bright Yellow / Gold
        GlowSpot(color: CGColor(red: 1.0, green: 0.84, blue: 0.15, alpha: 0.75), offset: CGPoint(x: -5, y: -48), radius: 70),
        // Top-Right: Magenta / Orchid
        GlowSpot(color: CGColor(red: 0.88, green: 0.25, blue: 0.82, alpha: 0.65), offset: CGPoint(x: 35, y: -38), radius: 75),
        // Right: Deep Violet / Royal Indigo
        GlowSpot(color: CGColor(red: 0.52, green: 0.28, blue: 0.98, alpha: 0.70), offset: CGPoint(x: 48, y: -5), radius: 80),
        // Bottom-Right: Electric Sapphire Blue
        GlowSpot(color: CGColor(red: 0.05, green: 0.50, blue: 1.0, alpha: 0.75), offset: CGPoint(x: 38, y: 35), radius: 85),
        // Bottom-Center: Cyan / Turquoise
        GlowSpot(color: CGColor(red: 0.0, green: 0.82, blue: 0.92, alpha: 0.70), offset: CGPoint(x: 0, y: 50), radius: 75),
        // Bottom-Left: Emerald / Spring Mint Green
        GlowSpot(color: CGColor(red: 0.18, green: 0.86, blue: 0.48, alpha: 0.65), offset: CGPoint(x: -42, y: 35), radius: 75),
        // Center Core: Soft daylight fill
        GlowSpot(color: CGColor(red: 0.35, green: 0.70, blue: 1.0, alpha: 0.45), offset: CGPoint(x: 0, y: 0), radius: 95)
    ]

    for spot in spots {
        let centerPx = ptToPx(CGPoint(x: iconCenter.x + spot.offset.x, y: iconCenter.y + spot.offset.y))
        let radiusPx = spot.radius * scale
        let colors = [spot.color, spot.color.copy(alpha: 0.0)!] as CFArray
        let locations: [CGFloat] = [0.0, 1.0]
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            auraCtx.drawRadialGradient(
                grad,
                startCenter: centerPx,
                startRadius: 0,
                endCenter: centerPx,
                endRadius: radiusPx,
                options: [.drawsAfterEndLocation]
            )
        }
    }

    guard let unblurredAura = auraCtx.makeImage() else {
        fatalError("Failed to render unblurred aura")
    }

    // 2. High-radius Gaussian blur for smooth, continuous gradient diffusion
    let ciInput = CIImage(cgImage: unblurredAura)
    guard let filter = CIFilter(name: "CIGaussianBlur") else {
        fatalError("CIGaussianBlur unavailable")
    }
    filter.setValue(ciInput, forKey: kCIInputImageKey)
    filter.setValue(48.0 * scale, forKey: kCIInputRadiusKey)

    let ciContext = CIContext(options: nil)
    guard let outputCI = filter.outputImage,
          let blurredAura = ciContext.createCGImage(outputCI, from: CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight)) else {
        fatalError("Failed to blur aura")
    }

    // 3. Final Composite Context
    guard let finalCtx = CGContext(
        data: nil,
        width: pxWidth,
        height: pxHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to create final composite context")
    }

    // Clean, crisp solid background
    finalCtx.setFillColor(CGColor(red: 0.99, green: 0.99, blue: 0.995, alpha: 1.0))
    finalCtx.fill(CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight))

    // Draw the blurred gradient aura
    finalCtx.draw(blurredAura, in: CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight))

    // Draw the central directional arrow in point coordinates
    finalCtx.scaleBy(x: scale, y: scale)
    finalCtx.translateBy(x: 0, y: height)
    finalCtx.scaleBy(x: 1.0, y: -1.0)

    let arrowX: CGFloat = 330
    let arrowY: CGFloat = 195
    let armLength: CGFloat = 14
    let armSpread: CGFloat = 11

    finalCtx.saveGState()
    finalCtx.setStrokeColor(CGColor(red: 0.36, green: 0.38, blue: 0.42, alpha: 0.85))
    finalCtx.setLineWidth(4.2)
    finalCtx.setLineCap(.round)
    finalCtx.setLineJoin(.round)

    let path = CGMutablePath()
    path.move(to: CGPoint(x: arrowX - armSpread * 0.5, y: arrowY - armLength))
    path.addLine(to: CGPoint(x: arrowX + armSpread * 0.5, y: arrowY))
    path.addLine(to: CGPoint(x: arrowX - armSpread * 0.5, y: arrowY + armLength))

    finalCtx.addPath(path)
    finalCtx.strokePath()
    finalCtx.restoreGState()

    // 4. Save to PNG
    guard let finalCG = finalCtx.makeImage() else {
        fatalError("Failed to render final composite")
    }

    let rep = NSBitmapImageRep(cgImage: finalCG)
    rep.size = NSSize(width: width, height: height)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }

    try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
    print("✅ Background generated: \(outputPath)")
}

let args = CommandLine.arguments
let target = args.count > 1 ? args[1] : "Assets/dmg_background.png"
do {
    try generateDMGBackground(outputPath: target)
} catch {
    FileHandle.standardError.write(Data("Failed to save DMG background: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
