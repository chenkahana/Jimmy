import SwiftUI
import UIKit

enum ArtworkColorExtractor {
    /// The artwork's most common color: the image drawn at 40 × 40, its pixels bucketed by color, and the
    /// average of the largest bucket. Runs off the main actor.
    @concurrent
    static func dominantColor(of image: UIImage) async -> Color? {
        guard let cgImage = image.cgImage else { return nil }

        let size = 40
        var pixelData = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(
            data: &pixelData,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var colorCounts: [UInt32: Int] = [:]
        var colorSums: [UInt32: (r: Int, g: Int, b: Int)] = [:]
        for i in stride(from: 0, to: pixelData.count, by: 4) {
            let r = pixelData[i], g = pixelData[i + 1], b = pixelData[i + 2]
            let key = UInt32(r / 32) << 16 | UInt32(g / 32) << 8 | UInt32(b / 32)
            colorCounts[key, default: 0] += 1
            colorSums[key, default: (0, 0, 0)].r += Int(r)
            colorSums[key]?.g += Int(g)
            colorSums[key]?.b += Int(b)
        }

        // The average of the pixels in the most common bucket, not the bucket's lower corner,
        // which would pull every color toward black.
        guard let dominantKey = colorCounts.max(by: { $0.value < $1.value })?.key,
              let sums = colorSums[dominantKey] else { return nil }
        let count = CGFloat(max(colorCounts[dominantKey] ?? 1, 1))
        return Color(red: CGFloat(sums.r) / count / 255,
                     green: CGFloat(sums.g) / count / 255,
                     blue: CGFloat(sums.b) / count / 255)
    }
}
