@preconcurrency import AVFoundation
@preconcurrency import AVKit
import CoreMedia
import CoreVideo
import SwiftUI
import UIKit

final class PiPSampleBufferHostView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var sampleBufferLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}

struct PiPHostRepresentable: UIViewRepresentable {
    @ObservedObject var pipController: FloatingLyricsPiPController

    func makeUIView(context: Context) -> PiPSampleBufferHostView {
        let view = PiPSampleBufferHostView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        pipController.attach(layer: view.sampleBufferLayer)
        return view
    }

    func updateUIView(_ uiView: PiPSampleBufferHostView, context: Context) {
        pipController.attach(layer: uiView.sampleBufferLayer)
    }
}

/// Renders real-time synced lyrics into an `IOSurface`-backed `AVSampleBufferDisplayLayer`
/// so iOS floats a live PiP lyric card above the Home Screen or other apps with zero throttling.
@MainActor
final class FloatingLyricsPiPController: NSObject, ObservableObject {
    private static let enabledDefaultsKey = "hayds_pip_enabled"
    private static let frameWidth = 960
    private static let frameHeight = 260

    @Published var isAutoPiPEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isAutoPiPEnabled, forKey: Self.enabledDefaultsKey)
            pipController?.canStartPictureInPictureAutomaticallyFromInline = isAutoPiPEnabled
        }
    }

    @Published private(set) var isPiPActive: Bool = false

    var onTogglePlayPause: ((Bool) -> Void)?

    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var pipController: AVPictureInPictureController?
    nonisolated(unsafe) private var atomicIsPaused: Bool = true
    private var presentationSeconds: Double = 0

    override init() {
        if UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) == nil {
            self.isAutoPiPEnabled = true
        } else {
            self.isAutoPiPEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        }
        super.init()
    }

    func attach(layer: AVSampleBufferDisplayLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        guard displayLayer !== layer else {
            pipController?.canStartPictureInPictureAutomaticallyFromInline = isAutoPiPEnabled
            return
        }

        displayLayer = layer
        layer.videoGravity = .resizeAspect

        updateFrame(
            trackTitle: "Hayd's Lyrics",
            artistName: "Spotify Companion",
            currentLine: "Play any song in Spotify",
            translatedLine: nil,
            nextLine: "Floating lyrics sync here automatically",
            direction: .ltr,
            isPlaying: false,
            progress: 0.0
        )

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = isAutoPiPEnabled
        self.pipController = controller
    }

    func toggleAutoPiP() {
        isAutoPiPEnabled.toggle()
        pipController?.canStartPictureInPictureAutomaticallyFromInline = isAutoPiPEnabled
        if !isAutoPiPEnabled && (pipController?.isPictureInPictureActive == true) {
            pipController?.stopPictureInPicture()
        }
    }

    func updateFrame(
        trackTitle: String,
        artistName: String,
        currentLine: String,
        translatedLine: String?,
        nextLine: String?,
        direction: ScriptDirection,
        isPlaying: Bool,
        progress: Double
    ) {
        let playChanged = (atomicIsPaused == isPlaying)
        atomicIsPaused = !isPlaying
        pipController?.canStartPictureInPictureAutomaticallyFromInline = isAutoPiPEnabled
        if playChanged {
            pipController?.invalidatePlaybackState()
        }

        guard let layer = displayLayer else { return }
        guard let sampleBuffer = makeSampleBuffer(
            trackTitle: trackTitle,
            artistName: artistName,
            currentLine: currentLine,
            translatedLine: translatedLine,
            nextLine: nextLine,
            direction: direction,
            isPlaying: isPlaying,
            progress: progress
        ) else {
            return
        }

        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
        }
        renderer.enqueue(sampleBuffer)
    }

    private func makeSampleBuffer(
        trackTitle: String,
        artistName: String,
        currentLine: String,
        translatedLine: String?,
        nextLine: String?,
        direction: ScriptDirection,
        isPlaying: Bool,
        progress: Double
    ) -> CMSampleBuffer? {
        let width = Self.frameWidth
        let height = Self.frameHeight

        let pixelAttributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]

        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            pixelAttributes as CFDictionary,
            &pixelBufferOut
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        UIColor(red: 0.04, green: 0.06, blue: 0.11, alpha: 1.0).setFill()
        UIRectFill(bounds)

        let padX: CGFloat = 34
        let contentW = CGFloat(width) - (padX * 2)

        // Subtle mint status dot + track header
        let mintColor = UIColor(red: 0.42, green: 0.94, blue: 0.84, alpha: 1.0)
        let dotColor = isPlaying ? mintColor : UIColor(white: 1.0, alpha: 0.42)
        dotColor.setFill()
        UIBezierPath(ovalIn: CGRect(x: padX, y: 27, width: 10, height: 10)).fill()

        let headerText = artistName.isEmpty ? trackTitle : "\(trackTitle) · \(artistName)"
        let headerFont = Self.roundedFont(size: 20, weight: .semibold)
        let headerParagraph = NSMutableParagraphStyle()
        headerParagraph.lineBreakMode = .byTruncatingTail
        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: headerFont,
            .foregroundColor: UIColor(white: 1.0, alpha: 0.65),
            .paragraphStyle: headerParagraph
        ]
        (headerText as NSString).draw(
            with: CGRect(x: padX + 20, y: 18, width: contentW - 20, height: 28),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: headerAttrs,
            context: nil
        )

        // Primary current lyric line (up to 2 lines, RTL-aware)
        let isRTL = (direction == .rtl)
        let primaryParagraph = NSMutableParagraphStyle()
        primaryParagraph.alignment = isRTL ? .right : .left
        primaryParagraph.baseWritingDirection = isRTL ? .rightToLeft : .leftToRight
        primaryParagraph.lineBreakMode = .byWordWrapping
        primaryParagraph.lineSpacing = 3

        let primaryFont = Self.roundedFont(size: 34, weight: .bold)
        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: primaryFont,
            .foregroundColor: UIColor.white,
            .paragraphStyle: primaryParagraph
        ]
        let displayPrimary = currentLine.isEmpty ? "♪" : currentLine
        (displayPrimary as NSString).draw(
            with: CGRect(x: padX, y: 58, width: contentW, height: 92),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: primaryAttrs,
            context: nil
        )

        // Translation line or upcoming lyric preview
        let secondaryText: String?
        let secondaryColor: UIColor
        let secondarySize: CGFloat
        let secondaryWeight: UIFont.Weight
        if let translated = translatedLine, !translated.isEmpty {
            secondaryText = translated
            secondaryColor = mintColor
            secondarySize = 24
            secondaryWeight = .semibold
        } else if let next = nextLine, !next.isEmpty {
            secondaryText = next
            secondaryColor = UIColor(white: 1.0, alpha: 0.48)
            secondarySize = 22
            secondaryWeight = .medium
        } else {
            secondaryText = nil
            secondaryColor = .clear
            secondarySize = 22
            secondaryWeight = .medium
        }

        if let secondaryText {
            let secRTL = (ScriptDirection.detect(in: secondaryText) == .rtl)
            let secParagraph = NSMutableParagraphStyle()
            secParagraph.alignment = secRTL ? .right : .left
            secParagraph.baseWritingDirection = secRTL ? .rightToLeft : .leftToRight
            secParagraph.lineBreakMode = .byTruncatingTail
            let secAttrs: [NSAttributedString.Key: Any] = [
                .font: Self.roundedFont(size: secondarySize, weight: secondaryWeight),
                .foregroundColor: secondaryColor,
                .paragraphStyle: secParagraph
            ]
            (secondaryText as NSString).draw(
                with: CGRect(x: padX, y: 162, width: contentW, height: 42),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: secAttrs,
                context: nil
            )
        }

        // Bottom track progress bar
        let barRect = CGRect(x: padX, y: 224, width: contentW, height: 8)
        UIColor(white: 1.0, alpha: 0.16).setFill()
        UIBezierPath(roundedRect: barRect, cornerRadius: 4).fill()

        let clampedProgress = CGFloat(min(1.0, max(0.0, progress)))
        if clampedProgress > 0 {
            let fillRect = CGRect(x: padX, y: 224, width: max(8, contentW * clampedProgress), height: 8)
            mintColor.setFill()
            UIBezierPath(roundedRect: fillRect, cornerRadius: 4).fill()
        }

        var formatDescOut: CMVideoFormatDescription?
        let descStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescOut
        )
        guard descStatus == noErr, let formatDesc = formatDescOut else {
            return nil
        }

        presentationSeconds += 0.1
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: 0.1, preferredTimescale: 600),
            presentationTimeStamp: CMTime(seconds: presentationSeconds, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )

        var sampleBufferOut: CMSampleBuffer?
        let bufStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBufferOut
        )
        guard bufStatus == noErr, let sampleBuffer = sampleBufferOut else {
            return nil
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let raw = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                raw,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        return sampleBuffer
    }

    private static func roundedFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }
}

extension FloatingLyricsPiPController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = true
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = false
        }
    }
}

extension FloatingLyricsPiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        Task { @MainActor [weak self] in
            self?.onTogglePlayPause?(playing)
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        atomicIsPaused
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
