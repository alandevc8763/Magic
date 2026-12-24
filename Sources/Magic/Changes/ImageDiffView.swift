import GitCore
import ImageIO
import SwiftUI

/// Both versions of a picture next to each other.
struct ImageDiffView: View {
    let images: FileImages
    @State private var old: Picture?
    @State private var new: Picture?
    @State private var isLoaded = false

    struct Picture: Sendable {
        let image: CGImage
        let width: Int, height: Int, bytes: Int
    }

    var body: some View {
        HStack(spacing: 0) {
            side("Before", images.old, old)
            Divider()
            side("After", images.new, new)
        }
        .task(id: images) {
            let images = images
            let result = await Task.detached { (Self.decode(images.old), Self.decode(images.new)) }.value
            guard !Task.isCancelled else { return }
            (old, new) = result
            isLoaded = true
        }
    }

    private func side(_ title: LocalizedStringKey, _ data: Data?, _ picture: Picture?) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Group {
                if let picture {
                    // Never bigger than it is.
                    Image(decorative: picture.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(maxWidth: CGFloat(picture.width), maxHeight: CGFloat(picture.height))
                        .background(Color(white: 0.5).opacity(0.25)).border(Color.secondary.opacity(0.4))
                } else if isLoaded {
                    Text(data == nil ? "Not available" : "This picture cannot be shown").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(verbatim: picture.map { "\($0.width) × \($0.height) · \($0.bytes.formatted(.byteCount(style: .file)))" } ?? " ")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A big picture is made smaller, as it is never shown in full.
    private static func decode(_ data: Data?) -> Picture? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2400, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = properties?[kCGImagePropertyPixelWidth] as? Int ?? image.width, height = properties?[kCGImagePropertyPixelHeight] as? Int ?? image.height
        // Turned by its orientation.
        if (width > height) != (image.width > image.height) { swap(&width, &height) }
        return Picture(image: image, width: width, height: height, bytes: data.count)
    }
}
