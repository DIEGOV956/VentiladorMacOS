// BrandIconViews.swift
// Unified application brand icon and dynamic halftone fan components.
// Built for macOS 27 with strict power and performance optimizations.

import SwiftUI
import AppKit

// MARK: - Halftone Fan Image Provider (Cached Singleton)

@MainActor
enum HalftoneFanImageProvider {
    private static var cachedTemplateImage: NSImage?
    private static var didAttemptLoad = false

    static var templateImage: NSImage? {
        if didAttemptLoad {
            return cachedTemplateImage
        }
        didAttemptLoad = true

        let possibleURLs: [URL?] = [
            Bundle.main.url(forResource: "fan_halftone", withExtension: "png"),
            Bundle.main.resourceURL?.appendingPathComponent("fan_halftone.png"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/fan_halftone.png"),
            URL(fileURLWithPath: "Ventilador.icon/Assets/fan_halftone.png"),
            URL(fileURLWithPath: "../Ventilador.icon/Assets/fan_halftone.png")
        ]

        for url in possibleURLs.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: url.path),
               let image = NSImage(contentsOf: url) {
                image.size = NSSize(width: 32, height: 32)
                image.isTemplate = true
                cachedTemplateImage = image
                return image
            }
        }

        return nil
    }
}

// MARK: - Application Icon Provider

/// Loads the checked-in application icon for every branded surface. The DMG
/// builder copies it as AppIcon.png; the source-tree fallbacks keep previews
/// and SwiftPM runs visually identical before packaging.
@MainActor
enum ApplicationIconImageProvider {
    private static var cachedImage: NSImage?
    private static var didAttemptLoad = false

    static var image: NSImage? {
        if didAttemptLoad { return cachedImage }
        didAttemptLoad = true

        let possibleURLs: [URL?] = [
            Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
            Bundle.main.url(forResource: "icon", withExtension: "png"),
            Bundle.main.resourceURL?.appendingPathComponent("AppIcon.png"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.png"),
            Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            Bundle.main.resourceURL?.appendingPathComponent("AppIcon.icns"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns"),
            URL(fileURLWithPath: "icon.png"),
            URL(fileURLWithPath: "../icon.png")
        ]

        for url in possibleURLs.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: url.path),
               let image = NSImage(contentsOf: url) {
                cachedImage = image
                return image
            }
        }

        if let appIcon = NSImage(named: NSImage.applicationIconName), appIcon.isValid {
            cachedImage = appIcon
            return appIcon
        }

        if let sharedIcon = NSApplication.shared.applicationIconImage, sharedIcon.isValid {
            cachedImage = sharedIcon
            return sharedIcon
        }

        return nil
    }
}

// MARK: - App Brand Icon View (Official Application Icon)

struct AppBrandIconView: View {
    let size: CGFloat
    var withShadow: Bool = true

    @Environment(\.colorScheme) private var colorScheme

    private var cornerRadius: CGFloat {
        size * 0.223
    }

    private var blueColor: Color {
        Color(nsColor: NSColor(displayP3Red: 0.15662, green: 0.22205, blue: 0.72510, alpha: 1.0))
    }

    private var darkColor: Color {
        Color(nsColor: NSColor(displayP3Red: 0.045, green: 0.045, blue: 0.055, alpha: 1.0))
    }

    var body: some View {
        let icon = ApplicationIconImageProvider.image
        ZStack {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                // Keep the UI usable when running an unbundled source preview.
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(colorScheme == .dark ? darkColor : blueColor)

                if let fanImage = HalftoneFanImageProvider.templateImage {
                    Image(nsImage: fanImage)
                        .resizable()
                        .renderingMode(.template)
                        .foregroundStyle(.white)
                        .scaledToFit()
                        .frame(width: size * 0.88, height: size * 0.88)
                } else {
                    Image(systemName: "fan.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white)
                        .frame(width: size * 0.65, height: size * 0.65)
                }
            }

            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(icon == nil
                        ? (colorScheme == .dark ? 0.15 : 0.28)
                        : 0.18),
                    lineWidth: max(0.5, size * 0.02)
                )
        }
        .frame(width: size, height: size)
        .shadow(
            color: Color.black.opacity(withShadow ? (colorScheme == .dark ? 0.35 : 0.22) : 0),
            radius: max(1.5, size * 0.06),
            x: 0,
            y: max(1.0, size * 0.03)
        )
        .accessibilityLabel("Icono de Ventilador macOS".localized)
    }
}

// MARK: - Dynamic Halftone Fan View (Rotates in sync with RPM)

struct DynamicHalftoneFanView: View {
    let rpm: Double
    let maxRPM: Double
    let isStopped: Bool
    let color: Color
    let size: CGFloat
    var allowsLiveAnimation: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    private var shouldAnimate: Bool {
        allowsLiveAnimation &&
        !reduceMotion &&
        !isStopped &&
        rpm.isFinite &&
        rpm > 50 &&
        controlActiveState == .key
    }

    /// Speed scaling: 800 RPM ≈ 0.8 rps, 4000 RPM ≈ 3.2 rps
    private var revolutionsPerSecond: Double {
        let normalized = min(max(rpm / 1200.0, 0.4), 3.5)
        return normalized
    }

    var body: some View {
        Group {
            if shouldAnimate {
                // SwiftUI follows the display's animation cadence, including
                // ProMotion. Sensor polling remains independent of rendering.
                TimelineView(.animation) { context in
                    let elapsed = context.date.timeIntervalSinceReferenceDate
                    let angle = (elapsed * revolutionsPerSecond * 360.0).truncatingRemainder(dividingBy: 360.0)
                    fanGlyph
                        .rotationEffect(.degrees(angle))
                }
            } else {
                fanGlyph
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isStopped
                ? "Ventilador detenido".localized
                : "Ventilador girando a %d RPM".localized(rpm.safeInt)
        )
    }

    @ViewBuilder
    private var fanGlyph: some View {
        if let fanImage = HalftoneFanImageProvider.templateImage {
            Image(nsImage: fanImage)
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(color)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: isStopped ? "pause.circle.fill" : "fan.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size * 0.85, height: size * 0.85)
        }
    }
}

// MARK: - Official Monochrome Menu Bar Icon

@MainActor
public enum MenuBarTemplateImageProvider {
    public static let pointSize: CGFloat = 16
    private static var cachedTemplateImage: NSImage?
    private static var didAttemptRender = false

    public static var templateImage: NSImage? {
        if didAttemptRender { return cachedTemplateImage }
        didAttemptRender = true
        guard let source = HalftoneFanImageProvider.templateImage,
              let artwork = croppedArtwork(from: source) else { return nil }

        let targetSize = NSSize(width: pointSize, height: pointSize)
        let image = NSImage(size: targetSize)
        let fit = pointSize / max(artwork.size.width, artwork.size.height)
        let artworkSize = NSSize(width: artwork.size.width * fit, height: artwork.size.height * fit)
        let destination = NSRect(
            x: (pointSize - artworkSize.width) / 2,
            y: (pointSize - artworkSize.height) / 2,
            width: artworkSize.width,
            height: artworkSize.height
        )

        for scale in [1, 2] {
            let pixels = Int(pointSize) * scale
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixels,
                pixelsHigh: pixels,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return nil }
            // AppKit derives the 1x/2x CGContext scale from this logical size.
            // Applying another scale transform would crop the Retina artwork.
            rep.size = targetSize
            guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            artwork.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()

            image.addRepresentation(rep)
        }

        image.isTemplate = true
        cachedTemplateImage = image
        return image
    }

    /// Preserve the official halftone and its fading edges. Only transparent
    /// outside padding is discarded; no filling, opacity boost or new outline.
    private static func croppedArtwork(from source: NSImage) -> NSImage? {
        guard let sourceImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: sourceImage.width,
                height: sourceImage.height,
                bitsPerComponent: 8,
                bytesPerRow: sourceImage.width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ), let data = context.data else { return nil }
        context.draw(sourceImage, in: CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var minX = sourceImage.width
        var minY = sourceImage.height
        var maxX = -1
        var maxY = -1
        for y in 0..<sourceImage.height {
            for x in 0..<sourceImage.width where bytes[y * context.bytesPerRow + x * 4 + 3] > 0 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY,
              let cropped = sourceImage.cropping(to: CGRect(
                x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1
              )) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }
}

struct MenuBarLogoView: View {
    var body: some View {
        Group {
            if let template = MenuBarTemplateImageProvider.templateImage {
                Image(nsImage: template)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Icono de Ventilador macOS".localized)
            } else {
                // Packaging requires the official asset. Never show an
                // unrelated fan or colored app tile if loading fails.
                Color.clear.accessibilityHidden(true)
            }
        }
        .frame(width: MenuBarTemplateImageProvider.pointSize, height: MenuBarTemplateImageProvider.pointSize)
    }
}
