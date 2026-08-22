#!/usr/bin/env swift

import AppKit
import AVFoundation
import CoreText
import CoreVideo
import Foundation

struct DemoSlide {
    let imageURL: URL
    let caption: String
}

let repositoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let mediaURL = repositoryURL
    .appendingPathComponent("Assets", isDirectory: true)
    .appendingPathComponent("Media", isDirectory: true)
    .appendingPathComponent("Reddit", isDirectory: true)

let slides = [
    DemoSlide(
        imageURL: mediaURL.appendingPathComponent("ventilador-3.3.4-hero.png"),
        caption: "Live thermal map and independent fan modes"
    ),
    DemoSlide(
        imageURL: mediaURL.appendingPathComponent("ventilador-3.3.4-sensors.png"),
        caption: "Adaptive sensor browser for the components each Mac exposes"
    ),
    DemoSlide(
        imageURL: mediaURL.appendingPathComponent("ventilador-3.3.4-history.png"),
        caption: "Thermal history, fan response, predictions, and applied decisions"
    ),
    DemoSlide(
        imageURL: mediaURL.appendingPathComponent("ventilador-3.3.4-learning.png"),
        caption: "Verifiable on-device learning with no account or telemetry"
    )
]

let outputURL = mediaURL.appendingPathComponent("ventilador-3.3.4-demo.mp4")
let canvasWidth = 1_280
let canvasHeight = 720
let framesPerSecond: Int32 = 30
let secondsPerSlide = 3.6
let transitionSeconds = 0.55
let totalFrameCount = Int(Double(slides.count) * secondsPerSlide * Double(framesPerSecond))

let images: [CGImage] = try slides.map { slide in
    guard let image = NSImage(contentsOf: slide.imageURL),
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        throw NSError(
            domain: "VentiladorDemo",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not load \(slide.imageURL.path)"]
        )
    }
    return cgImage
}

try? FileManager.default.removeItem(at: outputURL)
let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
let compression: [String: Any] = [
    AVVideoAverageBitRateKey: 5_500_000,
    AVVideoExpectedSourceFrameRateKey: framesPerSecond,
    AVVideoMaxKeyFrameIntervalKey: framesPerSecond * 2,
    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
]
let settings: [String: Any] = [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: canvasWidth,
    AVVideoHeightKey: canvasHeight,
    AVVideoCompressionPropertiesKey: compression
]
let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(
    assetWriterInput: input,
    sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: canvasWidth,
        kCVPixelBufferHeightKey as String: canvasHeight,
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ]
)

guard writer.canAdd(input) else {
    throw NSError(
        domain: "VentiladorDemo",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "The video writer rejected its input settings."]
    )
}
writer.add(input)
guard writer.startWriting() else {
    throw writer.error ?? NSError(
        domain: "VentiladorDemo",
        code: 3,
        userInfo: [NSLocalizedDescriptionKey: "The video writer could not start."]
    )
}
writer.startSession(atSourceTime: .zero)

func drawLine(
    _ text: String,
    font: NSFont,
    color: NSColor,
    at point: CGPoint,
    in context: CGContext
) {
    let attributed = NSAttributedString(
        string: text,
        attributes: [
            .font: font,
            .foregroundColor: color
        ]
    )
    let line = CTLineCreateWithAttributedString(attributed)
    context.saveGState()
    context.textMatrix = .identity
    context.textPosition = point
    CTLineDraw(line, context)
    context.restoreGState()
}

func imageRect(for image: CGImage) -> CGRect {
    let available = CGRect(x: 20, y: 84, width: canvasWidth - 40, height: canvasHeight - 108)
    let imageAspect = CGFloat(image.width) / CGFloat(image.height)
    let availableAspect = available.width / available.height
    let size: CGSize
    if imageAspect > availableAspect {
        size = CGSize(width: available.width, height: available.width / imageAspect)
    } else {
        size = CGSize(width: available.height * imageAspect, height: available.height)
    }
    return CGRect(
        x: available.midX - size.width / 2,
        y: available.midY - size.height / 2,
        width: size.width,
        height: size.height
    )
}

func drawImage(_ image: CGImage, alpha: CGFloat, in context: CGContext) {
    context.saveGState()
    context.setAlpha(alpha)
    let rect = imageRect(for: image)
    context.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor.black.withAlphaComponent(0.55).cgColor)
    context.draw(image, in: rect)
    context.restoreGState()
}

for frame in 0..<totalFrameCount {
    while !input.isReadyForMoreMediaData {
        Thread.sleep(forTimeInterval: 0.002)
    }

    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer else {
        throw NSError(
            domain: "VentiladorDemo",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Could not allocate a video frame."]
        )
    }

    CVPixelBufferLockBaseAddress(pixelBuffer, [])
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
    guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
          let context = CGContext(
            data: baseAddress,
            width: canvasWidth,
            height: canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                CGImageAlphaInfo.premultipliedFirst.rawValue
          ) else {
        throw NSError(
            domain: "VentiladorDemo",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Could not create a drawing context."]
        )
    }

    let frameTime = Double(frame) / Double(framesPerSecond)
    let rawSlide = min(Int(frameTime / secondsPerSlide), slides.count - 1)
    let localTime = frameTime - Double(rawSlide) * secondsPerSlide
    let transitionStart = secondsPerSlide - transitionSeconds
    let isTransitioning = localTime >= transitionStart && rawSlide < slides.count - 1
    let transition = isTransitioning
        ? min(max((localTime - transitionStart) / transitionSeconds, 0), 1)
        : 0

    let background = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor(calibratedRed: 0.035, green: 0.045, blue: 0.055, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.105, green: 0.070, blue: 0.125, alpha: 1).cgColor
        ] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        background,
        start: CGPoint(x: 0, y: canvasHeight),
        end: .zero,
        options: []
    )

    drawImage(images[rawSlide], alpha: CGFloat(1 - transition), in: context)
    if isTransitioning {
        drawImage(images[rawSlide + 1], alpha: CGFloat(transition), in: context)
    }

    context.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: 72))
    let captionIndex = isTransitioning && transition >= 0.5 ? rawSlide + 1 : rawSlide
    drawLine(
        slides[captionIndex].caption,
        font: .systemFont(ofSize: 22, weight: .semibold),
        color: .white,
        at: CGPoint(x: 30, y: 27),
        in: context
    )
    drawLine(
        "Ventilador macOS 3.3.4",
        font: .systemFont(ofSize: 16, weight: .bold),
        color: NSColor(calibratedRed: 0.20, green: 0.92, blue: 0.96, alpha: 1),
        at: CGPoint(x: 30, y: canvasHeight - 32),
        in: context
    )
    drawLine(
        "FREE  ·  OPEN SOURCE  ·  APPLE SILICON",
        font: .monospacedSystemFont(ofSize: 13, weight: .semibold),
        color: NSColor.white.withAlphaComponent(0.78),
        at: CGPoint(x: 918, y: canvasHeight - 31),
        in: context
    )

    let presentationTime = CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
    guard adaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
        throw writer.error ?? NSError(
            domain: "VentiladorDemo",
            code: 6,
            userInfo: [NSLocalizedDescriptionKey: "Could not append frame \(frame)."]
        )
    }
}

input.markAsFinished()
await writer.finishWriting()
guard writer.status == .completed else {
    throw writer.error ?? NSError(
        domain: "VentiladorDemo",
        code: 7,
        userInfo: [NSLocalizedDescriptionKey: "The video did not finish successfully."]
    )
}

print(outputURL.path)
