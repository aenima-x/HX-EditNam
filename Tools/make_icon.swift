// Draws the app's icon, Artwork/AppIcon.icns: HX Edit's X, and the word EFFECTS out of the unit's logo.
//   swift Tools/make_icon.swift            (from the repository's folder, with Artwork/hx-effects.png)
import AppKit

let art = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Artwork")
guard let file = try? Data(contentsOf: art.appending(path: "hx-effects.png")), let logo = NSBitmapImageRep(data: file)?.cgImage,
      let word = logo.cropping(to: CGRect(x: 301, y: 0, width: 461, height: 90)) else { fatalError("Artwork/hx-effects.png is missing") }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ stops: [(CGFloat, [CGFloat])]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { CGColor(colorSpace: space, components: $0.1 + [1])! } as CFArray, locations: stops.map(\.0))!
}
let blue = gradient([(0, [0.086, 0.118, 0.333]), (0.36, [0.059, 0.086, 0.243]), (0.72, [0.039, 0.047, 0.153]), (1, [0.022, 0.028, 0.090])])
let silver = gradient([(0, [0.97, 0.97, 0.97]), (1, [0.56, 0.56, 0.56])])

/// On a square of 1024. The word is left out where nobody could read it.
func icon(_ pixels: Int, withWord: Bool) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024), cornerWidth: 118, cornerHeight: 118, transform: nil))
    c.clip()
    let middle = CGPoint(x: 512, y: 512)
    c.drawRadialGradient(blue, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 710, options: .drawsAfterEndLocation)

    c.saveGState()
    if withWord { c.translateBy(x: 512, y: 590); c.scaleBy(x: 0.84, y: 0.84); c.translateBy(x: -512, y: -512) }
    for side in [[(175, 200), (487, 512), (175, 825), (134, 784), (405, 512), (134, 241)], [(849, 200), (537, 512), (849, 825), (890, 784), (619, 512), (890, 241)]] {
        c.addLines(between: side.map { CGPoint(x: $0.0, y: $0.1) })
        c.closePath()
    }
    c.clip()
    c.drawRadialGradient(silver, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 470, options: .drawsAfterEndLocation)
    c.restoreGState()

    if withWord {
        let w: CGFloat = 640, box = CGRect(x: 512 - w / 2, y: 118, width: w, height: w * 90 / 461)
        c.clip(to: box, mask: word.alphaMask)
        c.setFillColor(CGColor(colorSpace: space, components: [0.90, 0.90, 0.90, 1])!)
        c.fill(box)
    }
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
extension CGImage {
    /// Its transparency as a mask: white where there is something.
    var alphaMask: CGImage {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let r = CGRect(x: 0, y: 0, width: width, height: height), only = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        only.draw(self, in: r)
        only.setBlendMode(.sourceIn)
        only.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        only.fill(r)
        c.draw(only.makeImage()!, in: r)
        return c.makeImage()!
    }
}

let set = URL.temporaryDirectory.appending(path: "\(UUID()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] { try icon(points * scale, withWord: points >= 128).write(to: set.appending(path: "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png")) }
}
let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", art.appending(path: "AppIcon.icns").path])
tool.waitUntilExit()
print(tool.terminationStatus == 0 ? "Artwork/AppIcon.icns" : "iconutil failed")
