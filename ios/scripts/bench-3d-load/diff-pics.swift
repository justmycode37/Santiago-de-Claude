#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO

let args = CommandLine.arguments
guard args.count >= 5 else {
    fputs("Usage: diff-pics.swift <dir> <oldA> <oldB> <new>\n", stderr)
    exit(1)
}
let dir = args[1], oldA = args[2], oldB = args[3], newLbl = args[4]
let cities = ["zurich", "bern", "lauterbrunnen", "zermatt"]
let looks = ["light", "dark"]

func loadRGBA(_ path: String) -> (w: Int, h: Int, bytes: [UInt8])? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = img.width, h = img.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, bytes)
}

func compare(_ p1: String, _ p2: String) -> String {
    guard let a = loadRGBA(p1), let b = loadRGBA(p2), a.w == b.w, a.h == b.h else { return "missing" }
    let pixels = a.w * a.h
    var maxDiff = 0, gt2 = 0, sumAbs = 0.0, sumSq = 0.0
    for i in 0..<pixels {
        let o = i * 4
        let dr = abs(Int(a.bytes[o]) - Int(b.bytes[o]))
        let dg = abs(Int(a.bytes[o + 1]) - Int(b.bytes[o + 1]))
        let db = abs(Int(a.bytes[o + 2]) - Int(b.bytes[o + 2]))
        let m = max(dr, max(dg, db))
        if m > maxDiff { maxDiff = m }
        if m > 2 { gt2 += 1 }
        sumAbs += Double(dr + dg + db)
        sumSq += Double(dr * dr + dg * dg + db * db)
    }
    let meanAbs = sumAbs / Double(pixels * 3)
    let mse = sumSq / Double(pixels * 3)
    let psnr = mse > 0 ? 10.0 * log10((255.0 * 255.0) / mse) : 99.9
    let pct = Double(gt2) * 100.0 / Double(pixels)
    return String(format: "max=%d mean=%.2f >2px=%.2f%% PSNR=%.1fdB", maxDiff, meanAbs, pct, psnr)
}

print("### Pictures at Rest: Old-vs-Old Noise Floor (`\(oldA)` vs `\(oldB)`) & New-vs-Old (`\(newLbl)` vs `\(oldA)`)")
print("| Place | Look | Old vs Old (same code) | New vs Old (`\(newLbl)` vs `\(oldA)`) |")
print("|---|---|---|---|")
for city in cities {
    for look in looks {
        let fA = "\(dir)/\(oldA)-\(city)-\(look).png"
        let fB = "\(dir)/\(oldB)-\(city)-\(look).png"
        let fN = "\(dir)/\(newLbl)-\(city)-\(look).png"
        print("| \(city) | \(look) | \(compare(fA, fB)) | \(compare(fN, fA)) |")
    }
}
