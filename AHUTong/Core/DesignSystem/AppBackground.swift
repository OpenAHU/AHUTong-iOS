import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The selected photo is a local, downsampled JPEG without the source metadata.
@MainActor
final class AppBackgroundStore: ObservableObject {
    static let shared = AppBackgroundStore()

    @Published private(set) var image: UIImage?
    @Published var adjustments: BackgroundAdjustments {
        didSet { defaults.set(try? JSONEncoder().encode(adjustments), forKey: Self.editKey) }
    }
    private static let editKey = "background.adjustments.v1"
    private let defaults: UserDefaults
    private let fileURL: URL

    init(defaults: UserDefaults = AppRuntime.sessionDefaults, directory: URL? = nil) {
        self.defaults = defaults
        let directory = directory ?? (AppRuntime.usesIsolatedUITestStorage
            ? FileManager.default.temporaryDirectory.appendingPathComponent("ui-tests/background")
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Background"))
        fileURL = directory.appendingPathComponent("photo.jpg")
        adjustments = defaults.data(forKey: Self.editKey).flatMap {
            try? JSONDecoder().decode(BackgroundAdjustments.self, from: $0)
        } ?? BackgroundAdjustments(
            maskOpacity: defaults.object(forKey: "background.mask-opacity") as? Double ?? 0.5,
            motionEnabled: defaults.bool(forKey: "background.motion")
        )
        image = UIImage(contentsOfFile: fileURL.path)
        #if DEBUG && !LOCAL_SCHEDULE
        if AppRuntime.isDemoSession && ProcessInfo.processInfo.arguments.contains("--demo-background") {
            image = UIImage(named: "AppMark")
        }
        #endif
    }

    func prepare(_ data: Data) async throws -> BackgroundDraft {
        let jpeg = try await Task.detached(priority: .userInitiated) { try BackgroundPhoto.prepare(data) }.value
        try Task.checkCancellation()
        guard let image = UIImage(data: jpeg) else { throw BackgroundPhoto.ImportError.invalidImage }
        let initial = BackgroundAdjustments(maskOpacity: adjustments.maskOpacity, motionEnabled: adjustments.motionEnabled)
        return BackgroundDraft(image: image, jpeg: jpeg, adjustments: initial)
    }

    func save(_ draft: BackgroundDraft) async throws {
        if let jpeg = draft.jpeg {
            let fileURL = fileURL
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try jpeg.write(to: fileURL, options: .atomic)
            }.value
            image = draft.image
        }
        adjustments = draft.adjustments
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
        image = nil
        adjustments = BackgroundAdjustments()
    }

    var themeColor: String? {
        guard let cgImage = image?.cgImage else { return nil }
        return BackgroundPhoto.dominantColor(cgImage)
    }
}

private enum BackgroundPhoto {
    enum ImportError: LocalizedError {
        case invalidImage
        var errorDescription: String? { "无法读取这张照片，请换一张重试。" }
    }

    static func prepare(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ImportError.invalidImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ImportError.invalidImage }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImportError.invalidImage }
        return output as Data
    }

    static func dominantColor(_ image: CGImage) -> String? {
        var pixels = [UInt8](repeating: 0, count: 24 * 24 * 4)
        guard let context = CGContext(data: &pixels, width: 24, height: 24, bitsPerComponent: 8,
                                      bytesPerRow: 24 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        var buckets: [Int: Int] = [:]
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
            guard max(r, g, b) - min(r, g, b) >= 24 else { continue }
            let key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)
            buckets[key, default: 0] += 1
        }
        guard let key = buckets.max(by: {
            $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
        })?.key else { return nil }
        return String(format: "#FF%02X%02X%02X", ((key >> 8) & 15) * 17, ((key >> 4) & 15) * 17, (key & 15) * 17)
    }
}

struct BackgroundDraft: Identifiable {
    let id = UUID()
    let image: UIImage
    var jpeg: Data?
    var adjustments: BackgroundAdjustments
}

/// Pan is a fraction of the available travel, so the composition survives size changes.
struct BackgroundAdjustments: Codable, Equatable {
    var maskOpacity = 0.5
    var motionEnabled = false
    var motionRange: CGFloat = 12
    var zoom: CGFloat = 1
    var pan = CGSize.zero
    var turns = 0
    var mirrored = false
    // Older edits store the SwiftUI radius in points. Limit the rendered blur in display pixels.
    var blur: CGFloat = 0
    var saturation = 1.0
    var brightness = 0.0

    static let blurRange: ClosedRange<CGFloat> = 0...16
    static let blurStep: CGFloat = 0.5

    func blurPixels(at scale: CGFloat) -> CGFloat {
        let pixels = (blur * scale / Self.blurStep).rounded() * Self.blurStep
        return min(Self.blurRange.upperBound, max(Self.blurRange.lowerBound, pixels))
    }

    var sideways: Bool { !turns.isMultiple(of: 2) }

    func placement(image: CGSize, viewport: CGSize) -> (size: CGSize, travel: CGSize) {
        let source = sideways ? CGSize(width: image.height, height: image.width) : image
        let bleed = motionEnabled ? motionRange + 1 : 0
        let scale = max((viewport.width + 2 * bleed) / max(1, source.width),
                        (viewport.height + 2 * bleed) / max(1, source.height)) * max(1, zoom)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        let travel = CGSize(width: max(0, (size.width - viewport.width) / 2 - bleed),
                            height: max(0, (size.height - viewport.height) / 2 - bleed))
        return (size, travel)
    }

    func translated(from start: CGSize, by delta: CGSize, image: CGSize, viewport: CGSize) -> CGSize {
        let travel = placement(image: image, viewport: viewport).travel
        func shift(_ value: CGFloat, _ movement: CGFloat, _ limit: CGFloat) -> CGFloat {
            limit < 0.5 ? 0 : min(1, max(-1, value + movement / limit))
        }
        return CGSize(width: shift(start.width, delta.width, travel.width),
                      height: shift(start.height, delta.height, travel.height))
    }
}

struct AppBackgroundView: View {
    @ObservedObject private var store = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            AndroidParityPalette.background(colorScheme)
            if let image = store.image { BackgroundPhotoView(image: image, adjustments: store.adjustments) }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BackgroundPhotoView: View {
    let image: UIImage
    let adjustments: BackgroundAdjustments
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    var body: some View {
        MotionPhoto(image: image, adjustments: adjustments,
                    moving: visible && !reduceMotion && scenePhase == .active)
            .saturation(adjustments.saturation)
            .brightness(adjustments.brightness)
            .blur(radius: adjustments.blurPixels(at: displayScale) / displayScale, opaque: true)
            .overlay((colorScheme == .dark ? Color.black : Color.white).opacity(adjustments.maskOpacity))
            .clipped()
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}

private struct AppPageBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(AppBackgroundView())
    }
}

extension View {
    func appBackground() -> some View { modifier(AppPageBackground()) }
}

private struct MotionPhoto: UIViewRepresentable {
    let image: UIImage
    let adjustments: BackgroundAdjustments
    let moving: Bool

    func makeUIView(context: Context) -> MotionPhotoView { MotionPhotoView() }

    func updateUIView(_ view: MotionPhotoView, context: Context) {
        view.photo.image = image
        view.adjustments = adjustments
        view.setRange(moving && adjustments.motionEnabled ? adjustments.motionRange : 0)
        view.setNeedsLayout()
    }
}

@MainActor
enum BackgroundParallax {
    static func effect(range: CGFloat) -> UIMotionEffectGroup {
        let horizontal = UIInterpolatingMotionEffect(keyPath: "center.x", type: .tiltAlongHorizontalAxis)
        let vertical = UIInterpolatingMotionEffect(keyPath: "center.y", type: .tiltAlongVerticalAxis)
        // The wallpaper is behind the controls: move opposite the viewer offset.
        for axis in [horizontal, vertical] {
            axis.minimumRelativeValue = range
            axis.maximumRelativeValue = -range
        }
        let group = UIMotionEffectGroup()
        group.motionEffects = [horizontal, vertical]
        return group
    }
}

private final class MotionPhotoView: UIView {
    let photo = UIImageView()
    var adjustments = BackgroundAdjustments()
    private var range: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        photo.contentMode = .scaleAspectFill
        addSubview(photo)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = photo.image, !bounds.isEmpty else { return }
        let (size, travel) = adjustments.placement(image: image.size, viewport: bounds.size)
        photo.bounds.size = adjustments.sideways ? CGSize(width: size.height, height: size.width) : size
        photo.transform = CGAffineTransform(scaleX: adjustments.mirrored ? -1 : 1, y: 1)
            .rotated(by: CGFloat(adjustments.turns) * .pi / 2)
        photo.center = CGPoint(x: bounds.midX + travel.width * adjustments.pan.width,
                               y: bounds.midY + travel.height * adjustments.pan.height)
    }

    func setRange(_ value: CGFloat) {
        guard value != range else { return }
        range = value
        photo.motionEffects.forEach { photo.removeMotionEffect($0) }
        if value > 0 { photo.addMotionEffect(BackgroundParallax.effect(range: value)) }
    }
}
