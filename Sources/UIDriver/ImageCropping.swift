import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// Crops PNG screenshots to an element's frame.
enum ImageCropping {

    /// Crops `png` to `frame`, given in a coordinate space of `screen` size
    /// (points on iOS, pixels on Android). The image may be at a higher scale.
    static func crop(_ png: Data, to frame: CGRect, in screen: CGSize) throws -> Data {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw UIDriverError(.deviceUnavailable, "The screenshot isn't an image UIDriver can read")
        }
        // Landscape screenshots may come back in the other orientation's size.
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = screen.width > 0 ? max(width, height) / max(screen.width, screen.height) : 1
        let pixels = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !pixels.isNull, !pixels.isEmpty, let cropped = image.cropping(to: pixels) else {
            throw UIDriverError(.elementNotFound, "The element's frame \(frame) is outside the screenshot")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw UIDriverError(.deviceUnavailable, "Couldn't encode a PNG")
        }
        CGImageDestinationAddImage(destination, cropped, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw UIDriverError(.deviceUnavailable, "Couldn't encode a PNG")
        }
        return output as Data
        #else
        throw UIDriverError(.unsupported, "Screenshots of one element need macOS. Take one of the whole screen instead: app.screenshot()")
        #endif
    }
}
