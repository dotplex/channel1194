// A QR code for a short text, drawn by CoreImage, so that a view only shows an image.

import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public enum QRCodeImage {
    /// Black modules on white, each `moduleSize` pixels square, with at least the quiet zone
    /// of four modules that readers expect. Error correction level M. Nil if the text is too
    /// long for a QR code.
    public static func make(for text: String, moduleSize: Int = 10) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage, moduleSize > 0 else { return nil }
        // Four modules on each side, in addition to any margin the generator draws.
        let scale = CGFloat(moduleSize)
        let modules = code.extent.integral
        let scaled = code.samplingNearest()
            .transformed(by: CGAffineTransform(translationX: -modules.minX, y: -modules.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let quiet = 4 * scale
        let canvas = CGRect(x: -quiet, y: -quiet, width: scaled.extent.width + 2 * quiet,
                            height: scaled.extent.height + 2 * quiet)
        let image = scaled.composited(over: CIImage(color: .white).cropped(to: canvas))
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(image, from: canvas)
    }
}
