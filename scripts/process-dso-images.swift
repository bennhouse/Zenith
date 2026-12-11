// Prepares the DSS2 cutouts fetched by scripts/fetch-dso-images.py for the sky view:
// removes the sky background (median of the four corners) and fades the edges to black,
// so the images blend into the drawn sky with a screen blend and show no square border.
//   swift scripts/process-dso-images.swift <raw dir with manifest.json> Resources/Data/dsoimages
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: process-dso-images <raw> <out>"); exit(1) }
let raw = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

struct Entry: Codable { let id: String; let file: String; let fov: Double }
let manifest = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: raw.appendingPathComponent("manifest.json")))
var kept: [Entry] = []

for e in manifest {
    guard let src = CGImageSourceCreateWithURL(raw.appendingPathComponent(e.file) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("skip", e.id); continue }
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))

    // Background per channel: the lowest of the four corner medians (a nebula may fill some corners).
    var bg = [Double](repeating: 255, count: 3)
    let patch = 40
    for (cx, cy) in [(0, 0), (w - patch, 0), (0, h - patch), (w - patch, h - patch)] {
        for c in 0..<3 {
            var v: [UInt8] = []
            for y in cy..<cy + patch { for x in cx..<cx + patch { v.append(px[(y * w + x) * 4 + c]) } }
            v.sort()
            bg[c] = min(bg[c], Double(v[v.count / 2]))
        }
    }
    for y in 0..<h {
        for x in 0..<w {
            let dx = (Double(x) + 0.5) / Double(w) * 2 - 1, dy = (Double(y) + 0.5) / Double(h) * 2 - 1
            let r = (dx * dx + dy * dy).squareRoot()
            let t = min(1, max(0, (1 - r) / 0.3))          // 1 inside r < 0.7, 0 from r = 1
            let f = t * t * (3 - 2 * t)
            for c in 0..<3 {
                let i = (y * w + x) * 4 + c
                let v = max(0, Double(px[i]) - bg[c] * 1.05) * 255 / (255 - bg[c])
                px[i] = UInt8(min(255, v * f).rounded())
            }
        }
    }
    let outImg = ctx.makeImage()!
    let dst = CGImageDestinationCreateWithURL(out.appendingPathComponent(e.file) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, outImg, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    CGImageDestinationFinalize(dst)
    kept.append(e)
}
let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
try enc.encode(kept).write(to: out.appendingPathComponent("manifest.json"))
print("processed", kept.count)
