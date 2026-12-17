import SwiftUI
import UIKit

enum ArtworkColorExtractor {
    private struct CachedColors: Sendable {
        let dominant: Color
        let vibrant: Color
        let muted: Color
    }

    /// The artwork's most common color.
    static func dominantColor(of url: URL) async -> Color? {
        await extractColorsFromImage(url: url)?.dominant
    }

    /// Downloads and samples the artwork off the main actor.
    @concurrent
    private static func extractColorsFromImage(url: URL) async -> CachedColors? {
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let image = UIImage(data: data),
                  let cgImage = image.cgImage else { return nil }

            let size = 40
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            var pixelData = [UInt8](repeating: 0, count: size * size * 4)

            guard let context = CGContext(
                data: &pixelData,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }

            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

            var colorCounts: [UInt32: Int] = [:]
            var colorSums: [UInt32: (r: Int, g: Int, b: Int)] = [:]
            var maxSaturation: (h: CGFloat, s: CGFloat, b: CGFloat) = (0, 0, 0)
            var totalH: CGFloat = 0
            var totalS: CGFloat = 0
            var totalB: CGFloat = 0
            var pixelCount: CGFloat = 0

            for i in stride(from: 0, to: pixelData.count, by: 4) {
                let r = pixelData[i]
                let g = pixelData[i + 1]
                let b = pixelData[i + 2]

                let quantR = r / 32
                let quantG = g / 32
                let quantB = b / 32
                let key = UInt32(quantR) << 16 | UInt32(quantG) << 8 | UInt32(quantB)
                colorCounts[key, default: 0] += 1
                colorSums[key, default: (0, 0, 0)].r += Int(r)
                colorSums[key]?.g += Int(g)
                colorSums[key]?.b += Int(b)

                let uiColor = UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
                var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0
                uiColor.getHue(&h, saturation: &s, brightness: &br, alpha: nil)

                if s > maxSaturation.s {
                    maxSaturation = (h, s, br)
                }

                totalH += h
                totalS += s
                totalB += br
                pixelCount += 1
            }

            guard pixelCount > 0 else { return nil }

            // The average of the pixels in the most common bucket, not the bucket's lower corner,
            // which would pull every color toward black.
            let dominantKey = colorCounts.max(by: { $0.value < $1.value })?.key ?? 0
            let count = CGFloat(max(colorCounts[dominantKey] ?? 1, 1))
            let sums = colorSums[dominantKey] ?? (0, 0, 0)
            let dR = CGFloat(sums.r) / count / 255
            let dG = CGFloat(sums.g) / count / 255
            let dB = CGFloat(sums.b) / count / 255

            return CachedColors(
                dominant: Color(red: dR, green: dG, blue: dB),
                vibrant: Color(hue: maxSaturation.h, saturation: min(maxSaturation.s * 1.2, 1.0), brightness: min(maxSaturation.b * 1.1, 1.0)),
                muted: Color(hue: totalH / pixelCount, saturation: (totalS / pixelCount) * 0.5, brightness: (totalB / pixelCount) * 0.8)
            )
        } catch {
            return nil
        }
    }
}
