#!/usr/bin/env swift
import Foundation
import CoreGraphics
import AppKit

// 原生矢量绘制 AuraWall 高清 macOS 应用图标 (.icns) 与 Chromium 插件 PNG 图标集

func renderIcon(size: Int) -> Data? {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let s = CGFloat(size)
    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.225

    // 1. 圆角超椭圆背板裁剪
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // 2. 深邃极光紫蓝主渐变
    let bgColors = [
        CGColor(srgbRed: 0.07, green: 0.09, blue: 0.22, alpha: 1.0),
        CGColor(srgbRed: 0.16, green: 0.24, blue: 0.58, alpha: 1.0),
        CGColor(srgbRed: 0.38, green: 0.22, blue: 0.68, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: pad, y: pad), end: CGPoint(x: s - pad, y: s - pad), options: [])
    }

    // 3. 暖金日落光晕球体
    let orbCenter = CGPoint(x: s * 0.64, y: s * 0.64)
    let orbColors = [
        CGColor(srgbRed: 0.99, green: 0.72, blue: 0.35, alpha: 0.92),
        CGColor(srgbRed: 0.96, green: 0.38, blue: 0.58, alpha: 0.45),
        CGColor(srgbRed: 0.38, green: 0.22, blue: 0.68, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: orbColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawRadialGradient(
            radial,
            startCenter: orbCenter, startRadius: 0,
            endCenter: orbCenter, endRadius: rect.width * 0.46,
            options: []
        )
    }

    // 4. 层叠流光山峦剪影
    ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.75, blue: 0.86, alpha: 0.42))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: pad, y: pad))
    ctx.addLine(to: CGPoint(x: pad, y: s * 0.44))
    ctx.addQuadCurve(to: CGPoint(x: s - pad, y: s * 0.36), control: CGPoint(x: s * 0.45, y: s * 0.58))
    ctx.addLine(to: CGPoint(x: s - pad, y: pad))
    ctx.closePath()
    ctx.fillPath()

    ctx.setFillColor(CGColor(srgbRed: 0.05, green: 0.07, blue: 0.16, alpha: 0.86))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: pad, y: pad))
    ctx.addLine(to: CGPoint(x: pad, y: s * 0.30))
    ctx.addQuadCurve(to: CGPoint(x: s - pad, y: s * 0.34), control: CGPoint(x: s * 0.58, y: s * 0.46))
    ctx.addLine(to: CGPoint(x: s - pad, y: pad))
    ctx.closePath()
    ctx.fillPath()

    // 5. 四角星芒高光
    let starX = s * 0.34
    let starY = s * 0.67
    let arm = s * 0.11
    let waist = s * 0.026
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: starX, y: starY + arm))
    ctx.addQuadCurve(to: CGPoint(x: starX + arm, y: starY), control: CGPoint(x: starX + waist, y: starY + waist))
    ctx.addQuadCurve(to: CGPoint(x: starX, y: starY - arm), control: CGPoint(x: starX + waist, y: starY - waist))
    ctx.addQuadCurve(to: CGPoint(x: starX - arm, y: starY), control: CGPoint(x: starX - waist, y: starY - waist))
    ctx.addQuadCurve(to: CGPoint(x: starX, y: starY + arm), control: CGPoint(x: starX - waist, y: starY + waist))
    ctx.closePath()
    ctx.fillPath()

    ctx.restoreGState()

    // 6. 精致内发光高光边框
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.strokePath()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)

// 1. 生成浏览器扩展图标
let extIconDir = root.appendingPathComponent("BrowserExtension/icons", isDirectory: true)
try? fm.createDirectory(at: extIconDir, withIntermediateDirectories: true)
for sz in [16, 32, 48, 128] {
    if let png = renderIcon(size: sz) {
        try png.write(to: extIconDir.appendingPathComponent("icon\(sz).png"))
    }
}

// 2. 生成 macOS AppIcon.iconset 并打包 .icns
let resDir = root.appendingPathComponent("Resources", isDirectory: true)
let iconsetDir = resDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let iconSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in iconSpecs {
    if let png = renderIcon(size: px) {
        try png.write(to: iconsetDir.appendingPathComponent(name))
    }
}

let icnsOutput = resDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsOutput.path]
try proc.run()
proc.waitUntilExit()
try? fm.removeItem(at: iconsetDir)
print("Successfully generated AppIcon.icns and BrowserExtension icons.")
