// Makes Artwork/unit.png and Artwork/unit-rings.png, for the Footswitches tab, out of Line 6's picture of the HX Effects.
//   swift Tools/make_unit_picture.swift PHOTO        (800 x 588, transparent around the unit; from the repository's folder)
// unit.png: the unit alone, its six screens blank and the footswitches' rings unlit.
// unit-rings.png: the light of the six rings, white, for the app to colour.
import AppKit

guard CommandLine.arguments.count == 2, let data = try? Data(contentsOf: URL(filePath: CommandLine.arguments[1])), let photo = NSBitmapImageRep(data: data)?.cgImage,
      photo.width == 800, photo.height == 588 else { fatalError("usage: swift Tools/make_unit_picture.swift PHOTO (800 x 588)") }
let w = photo.width, h = photo.height, space = CGColorSpace(name: CGColorSpace.sRGB)!
func context() -> CGContext { CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)! }
let unit = context(), rings = context()
unit.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h))
let p = unit.data!.assumingMemoryBound(to: UInt8.self), r = rings.data!.assumingMemoryBound(to: UInt8.self)
func at(_ x: Int, _ y: Int) -> Int { (y * w + x) * 4 }

// the third ring is hardly lit in the photo: the second one's stands in for it
let radius = 27.5
for y in 268...325 { for x in 307...363 where hypot(Double(x) - 335, Double(y) - 296) <= radius { for k in 0..<4 { p[at(x + 186, y) + k] = p[at(x, y) + k] } } }

for (cx, cy) in [(148.0, 297.0), (335, 296), (521, 296), (151.5, 496.5), (335.5, 495.5), (521, 495)] {
    func inside(_ x: Int, _ y: Int) -> Bool { hypot(Double(x) - cx, Double(y) - cy) <= radius }
    let box = (Int(cy) - 30...Int(cy) + 30).flatMap { y in (Int(cx) - 30...Int(cx) + 30).map { (x: $0, y: y) } }.filter { inside($0.x, $0.y) }
    func colour(_ i: Int) -> Double { let c = [p[i], p[i + 1], p[i + 2]]; return Double(c.max()! - c.min()!) / 255 }
    let full = box.map { colour(at($0.x, $0.y)) }.sorted()[box.count * 7 / 10]          // most of the ring
    for (x, y) in box {
        let i = at(x, y), lit = min(1, max(0, colour(i) / full * 1.25 - 0.25))
        let light = Double(max(p[i], p[i + 1], p[i + 2])) / 255, grey = (0.35 * Double(p[i]) + 0.45 * Double(p[i + 1]) + 0.2 * Double(p[i + 2]))
        for k in 0..<3 { p[i + k] = UInt8(Double(p[i + k]) * (1 - lit) + min(70, 26 + grey * 0.22) * lit) }
        if lit > 0 || hypot(Double(x) - cx, Double(y) - cy) > radius - 4 {              // nothing of the old colour at the edges
            let g = UInt8(min(p[i], p[i + 1], p[i + 2]))
            for k in 0..<3 { p[i + k] = UInt8((Int(g) * 3 + Int(p[i + k])) / 4) }
        }
        let a = UInt8(255 * lit * min(1, 0.75 + light * 0.25))
        for k in 0..<4 { r[i + k] = a }
    }
}

// the screens, as they are between the letters
let blue = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.165, green: 0.200, blue: 0.243, alpha: 1), CGColor(srgbRed: 0.110, green: 0.137, blue: 0.176, alpha: 1)] as CFArray, locations: [0, 1])!
for (x, y) in [(73.5, 193.5), (261, 193.5), (448.5, 193.5), (76, 395.5), (261.5, 395.5), (448.5, 395.5)] {
    let s = CGRect(x: x, y: Double(h) - y - 38, width: 148.5, height: 38)
    unit.saveGState()
    unit.addPath(CGPath(roundedRect: s, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)); unit.clip()
    unit.translateBy(x: s.midX, y: s.midY); unit.scaleBy(x: 1, y: 0.4)
    unit.drawRadialGradient(blue, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 80, options: .drawsAfterEndLocation)
    unit.restoreGState()
}

let body = CGRect(x: 20, y: 42, width: 760, height: 514)        // without what the picture has around it
for (c, name) in [(unit, "unit.png"), (rings, "unit-rings.png")] {
    let url = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Artwork/\(name)")
    try NSBitmapImageRep(cgImage: c.makeImage()!.cropping(to: body)!).representation(using: .png, properties: [:])!.write(to: url)
    print("Artwork/\(name)")
}
