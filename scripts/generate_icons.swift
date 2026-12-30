#!/usr/bin/env swift
import Foundation
import CoreGraphics
import AppKit
import SwiftUI

// 原生矢量光学渲染 AuraWall「灵境玻璃视窗 (Liquid Glass Portal)」macOS 应用图标 (.icns)、README 展示徽标与 Chromium 扩展图标集

enum IconCanvasMode {
    /// macOS 标准应用图标网格（遵循 Apple HIG ~80.5% 连续超椭圆主体占比 + 立体悬浮底阴影）
    case macOSApp
    /// 浏览器工具栏紧凑徽标（满幅高占比 + 小尺寸光学简化，确保 16px/32px 锐利饱满）
    case compactBadge
}

enum IconColorPalette: String {
    /// 经典黑曜午夜深色系
    case dark
    /// 晴空冰晶晨曦浅色系
    case light
}

/// 生成 Apple 原生连续曲率超椭圆 (Continuous Curvature Squircle) CGPath
func continuousSquirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .path(in: rect)
        .cgPath
}

/// 生成四角星芒矢量路径（竖轴微修长，腰线灵动内收）
func fourPointStarPath(center: CGPoint, armX: CGFloat, armY: CGFloat, waist: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: center.x, y: center.y + armY))
    p.addQuadCurve(to: CGPoint(x: center.x + armX, y: center.y),
                   control: CGPoint(x: center.x + waist, y: center.y + waist))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - armY),
                   control: CGPoint(x: center.x + waist, y: center.y - waist))
    p.addQuadCurve(to: CGPoint(x: center.x - armX, y: center.y),
                   control: CGPoint(x: center.x - waist, y: center.y - waist))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + armY),
                   control: CGPoint(x: center.x - waist, y: center.y + waist))
    p.closeSubpath()
    return p
}

/// 在给定线性路径段上绘制渐变描边
func strokePathWithLinearGradient(
    _ ctx: CGContext,
    path: CGPath,
    lineWidth: CGFloat,
    colors: [CGColor],
    locations: [CGFloat],
    start: CGPoint,
    end: CGPoint,
    colorSpace: CGColorSpace
) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setLineWidth(lineWidth)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) {
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    ctx.restoreGState()
}

func renderIcon(size: Int, mode: IconCanvasMode = .macOSApp, palette: IconColorPalette = .dark) -> Data? {
    let isLight = (palette == .light)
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

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let s = CGFloat(size)
    let isMicro = (size <= 36)

    // 1. 计算背板超椭圆几何边界
    let rect: CGRect
    switch mode {
    case .macOSApp:
        let pad = s * 0.09765625 // 100 / 1024 标准 HIG 留白
        let yBias = s * 0.008    // 微微上移为底部悬浮阴影留出自然呼吸余量
        rect = CGRect(x: pad, y: pad + yBias, width: s - pad * 2, height: s - pad * 2)
    case .compactBadge:
        let pad = max(1.0, round(s * 0.045))
        rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    }

    let w = rect.width
    let h = rect.height
    let bgRadius = w * 0.228
    let bgPath = continuousSquirclePath(in: rect, cornerRadius: bgRadius)

    // 2. 绘制背板外部立体悬浮阴影（macOS 原生 Dock 悬浮质感）
    if mode == .macOSApp && size >= 32 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.018),
            blur: s * 0.036,
            color: isLight
                ? CGColor(srgbRed: 0.16, green: 0.25, blue: 0.48, alpha: 0.26)
                : CGColor(srgbRed: 0.02, green: 0.03, blue: 0.10, alpha: 0.50)
        )
        ctx.addPath(bgPath)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.90, green: 0.94, blue: 0.99, alpha: 1.0)
                : CGColor(srgbRed: 0.04, green: 0.06, blue: 0.16, alpha: 1.0)
        )
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 进入主超椭圆内部裁剪区
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // 3. 底板主渐变（深色黑曜午夜 vs 浅色珠光晴空冰雾）
    let baseColors: [CGColor] = isLight ? [
        CGColor(srgbRed: 0.955, green: 0.978, blue: 1.000, alpha: 1.0),
        CGColor(srgbRed: 0.875, green: 0.928, blue: 0.995, alpha: 1.0),
        CGColor(srgbRed: 0.835, green: 0.872, blue: 0.972, alpha: 1.0)
    ] : [
        CGColor(srgbRed: 0.065, green: 0.095, blue: 0.235, alpha: 1.0),
        CGColor(srgbRed: 0.042, green: 0.058, blue: 0.155, alpha: 1.0),
        CGColor(srgbRed: 0.024, green: 0.030, blue: 0.085, alpha: 1.0)
    ]
    if let baseGrad = CGGradient(colorsSpace: colorSpace, colors: baseColors as CFArray, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            baseGrad,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }

    // 4. 背板深处环境呼吸极光
    ctx.saveGState()
    ctx.setBlendMode(isLight ? .normal : .screen)

    let ambientOrbs: [(center: CGPoint, radius: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat, alpha: CGFloat)] = isLight ? [
        (CGPoint(x: rect.minX + w * 0.20, y: rect.maxY - h * 0.18), w * 0.65, 0.26, 0.80, 0.96, 0.34),
        (CGPoint(x: rect.maxX - w * 0.16, y: rect.maxY - h * 0.22), w * 0.70, 0.64, 0.50, 0.98, 0.30),
        (CGPoint(x: rect.maxX - w * 0.20, y: rect.minY + h * 0.16), w * 0.62, 0.98, 0.56, 0.74, 0.32),
        (CGPoint(x: rect.minX + w * 0.24, y: rect.minY + h * 0.18), w * 0.55, 0.36, 0.64, 0.98, 0.28)
    ] : [
        // 左上冰川青灵光
        (CGPoint(x: rect.minX + w * 0.20, y: rect.maxY - h * 0.18), w * 0.65, 0.05, 0.74, 0.88, 0.44),
        // 右上霓虹紫罗兰光晕
        (CGPoint(x: rect.maxX - w * 0.16, y: rect.maxY - h * 0.22), w * 0.70, 0.52, 0.24, 0.96, 0.50),
        // 右下晨曦珊瑚玫金柔光
        (CGPoint(x: rect.maxX - w * 0.20, y: rect.minY + h * 0.16), w * 0.62, 0.95, 0.34, 0.58, 0.38),
        // 左下深海电光蓝托底
        (CGPoint(x: rect.minX + w * 0.24, y: rect.minY + h * 0.18), w * 0.55, 0.14, 0.38, 0.94, 0.34)
    ]

    for orb in ambientOrbs {
        let colors = [
            CGColor(srgbRed: orb.r, green: orb.g, blue: orb.b, alpha: orb.alpha),
            CGColor(srgbRed: orb.r, green: orb.g, blue: orb.b, alpha: orb.alpha * 0.35),
            CGColor(srgbRed: orb.r, green: orb.g, blue: orb.b, alpha: 0.0)
        ] as CFArray
        if let rad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.48, 1.0]) {
            ctx.drawRadialGradient(
                rad,
                startCenter: orb.center, startRadius: 0,
                endCenter: orb.center, endRadius: orb.radius,
                options: []
            )
        }
    }
    ctx.restoreGState()

    // 远景深空微星点缀（仅中大尺寸绘制，增强深邃层次）
    if size >= 128 {
        let tinyStars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.18, 0.84, 0.0045, 0.42),
            (0.28, 0.88, 0.0032, 0.28),
            (0.84, 0.26, 0.0040, 0.34),
            (0.15, 0.28, 0.0035, 0.26)
        ]
        for (sx, sy, sr, sa) in tinyStars {
            let dotRect = CGRect(
                x: rect.minX + w * sx - w * sr,
                y: rect.minY + h * sy - h * sr,
                width: w * sr * 2,
                height: h * sr * 2
            )
            ctx.setFillColor(
                isLight
                    ? CGColor(srgbRed: 0.36, green: 0.54, blue: 0.86, alpha: sa * 0.85)
                    : CGColor(srgbRed: 0.92, green: 0.97, blue: 1.0, alpha: sa)
            )
            ctx.fillEllipse(in: dotRect)
        }
    }

    // 5. 后景交叠水晶玻璃卡（象征多屏壁纸与暖霞昼夜流转层）
    do {
        ctx.saveGState()
        let backW = isMicro ? w * 0.65 : w * 0.64
        let backH = isMicro ? h * 0.47 : h * 0.46
        let backCenter = CGPoint(
            x: rect.midX + w * (isMicro ? 0.095 : 0.105),
            y: rect.midY + h * (isMicro ? 0.105 : 0.118)
        )
        ctx.translateBy(x: backCenter.x, y: backCenter.y)
        ctx.rotate(by: -7.0 * .pi / 180.0)

        let backLocalRect = CGRect(x: -backW / 2, y: -backH / 2, width: backW, height: backH)
        let backRadius = backW * 0.165
        let backPath = continuousSquirclePath(in: backLocalRect, cornerRadius: backRadius)

        // 后层卡片投影
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.018),
            blur: w * 0.038,
            color: isLight
                ? CGColor(srgbRed: 0.18, green: 0.28, blue: 0.54, alpha: 0.20)
                : CGColor(srgbRed: 0.01, green: 0.02, blue: 0.08, alpha: 0.52)
        )
        ctx.addPath(backPath)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.95, green: 0.97, blue: 1.0, alpha: 0.72)
                : CGColor(srgbRed: 0.15, green: 0.16, blue: 0.36, alpha: 0.48)
        )
        ctx.fillPath()
        ctx.restoreGState()

        // 后层玻璃内部暖霞紫金透射渐变（与前层冷调极光形成冷暖双屏对比）
        ctx.saveGState()
        ctx.addPath(backPath)
        ctx.clip()
        let backGlassColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.48, green: 0.80, blue: 1.00, alpha: 0.52),
            CGColor(srgbRed: 0.74, green: 0.56, blue: 0.98, alpha: 0.50),
            CGColor(srgbRed: 0.99, green: 0.60, blue: 0.72, alpha: 0.58)
        ] : [
            CGColor(srgbRed: 0.36, green: 0.72, blue: 0.98, alpha: 0.36),
            CGColor(srgbRed: 0.64, green: 0.36, blue: 0.96, alpha: 0.38),
            CGColor(srgbRed: 0.98, green: 0.48, blue: 0.58, alpha: 0.48)
        ]
        if let backGrad = CGGradient(colorsSpace: colorSpace, colors: backGlassColors as CFArray, locations: [0.0, 0.48, 1.0]) {
            ctx.drawLinearGradient(
                backGrad,
                start: CGPoint(x: backLocalRect.minX, y: backLocalRect.maxY),
                end: CGPoint(x: backLocalRect.maxX, y: backLocalRect.minY),
                options: []
            )
        }

        // 后层卡片右上角暖琥珀金流光点染
        let warmGlowColors = (isLight ? [
            CGColor(srgbRed: 1.0, green: 0.84, blue: 0.46, alpha: 0.62),
            CGColor(srgbRed: 0.99, green: 0.58, blue: 0.74, alpha: 0.28),
            CGColor(srgbRed: 0.72, green: 0.52, blue: 0.96, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 1.0, green: 0.78, blue: 0.36, alpha: 0.62),
            CGColor(srgbRed: 0.98, green: 0.42, blue: 0.64, alpha: 0.25),
            CGColor(srgbRed: 0.62, green: 0.28, blue: 0.88, alpha: 0.0)
        ]) as CFArray
        if let warmRad = CGGradient(colorsSpace: colorSpace, colors: warmGlowColors, locations: [0.0, 0.52, 1.0]) {
            let glowPt = CGPoint(x: backLocalRect.maxX - backW * 0.20, y: backLocalRect.maxY - backH * 0.24)
            ctx.drawRadialGradient(
                warmRad,
                startCenter: glowPt, startRadius: 0,
                endCenter: glowPt, endRadius: backW * 0.56,
                options: []
            )
        }
        ctx.restoreGState()

        // 后层水晶玻璃高光折射边
        strokePathWithLinearGradient(
            ctx,
            path: backPath,
            lineWidth: max(1.0, w * (isMicro ? 0.018 : 0.0115)),
            colors: isLight ? [
                CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.94),
                CGColor(srgbRed: 0.84, green: 0.74, blue: 1.00, alpha: 0.70),
                CGColor(srgbRed: 1.00, green: 0.78, blue: 0.72, alpha: 0.65)
            ] : [
                CGColor(srgbRed: 0.90, green: 0.97, blue: 1.0, alpha: 0.72),
                CGColor(srgbRed: 0.82, green: 0.64, blue: 1.0, alpha: 0.46),
                CGColor(srgbRed: 1.0, green: 0.72, blue: 0.62, alpha: 0.36)
            ],
            locations: [0.0, 0.52, 1.0],
            start: CGPoint(x: backLocalRect.minX, y: backLocalRect.maxY),
            end: CGPoint(x: backLocalRect.maxX, y: backLocalRect.minY),
            colorSpace: colorSpace
        )
        ctx.restoreGState()
    }

    // 6. 核心前景主体：悬浮「Liquid Glass 灵境桌面视窗」
    let winW = isMicro ? w * 0.78 : w * 0.745
    let winH = isMicro ? h * 0.59 : h * 0.555
    let winRect = CGRect(
        x: rect.midX - winW * (isMicro ? 0.525 : 0.535),
        y: rect.midY - winH * (isMicro ? 0.545 : 0.575),
        width: winW,
        height: winH
    )
    let winRadius = winW * 0.152
    let winPath = continuousSquirclePath(in: winRect, cornerRadius: winRadius)

    // 6.1 主视窗立体悬浮阴影（与后层玻璃卡拉开强烈 3D 景深）
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: w * 0.006, height: -w * 0.030),
        blur: w * 0.058,
        color: isLight
            ? CGColor(srgbRed: 0.12, green: 0.22, blue: 0.46, alpha: 0.32)
            : CGColor(srgbRed: 0.01, green: 0.015, blue: 0.06, alpha: 0.76)
    )
    ctx.addPath(winPath)
    ctx.setFillColor(
        isLight
            ? CGColor(srgbRed: 0.94, green: 0.97, blue: 1.00, alpha: 0.97)
            : CGColor(srgbRed: 0.08, green: 0.12, blue: 0.26, alpha: 0.96)
    )
    ctx.fillPath()
    ctx.restoreGState()

    // 6.2 Liquid Glass 磨砂玻璃外框材质基底
    ctx.saveGState()
    ctx.addPath(winPath)
    ctx.clip()

    let frostColors: [CGColor] = isLight ? [
        CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.88),
        CGColor(srgbRed: 0.82, green: 0.90, blue: 0.99, alpha: 0.65),
        CGColor(srgbRed: 0.91, green: 0.85, blue: 0.99, alpha: 0.72)
    ] : [
        CGColor(srgbRed: 0.78, green: 0.92, blue: 1.0, alpha: 0.36),
        CGColor(srgbRed: 0.34, green: 0.46, blue: 0.80, alpha: 0.22),
        CGColor(srgbRed: 0.62, green: 0.44, blue: 0.88, alpha: 0.30)
    ]
    if let frostGrad = CGGradient(colorsSpace: colorSpace, colors: frostColors as CFArray, locations: [0.0, 0.5, 1.0]) {
        ctx.drawLinearGradient(
            frostGrad,
            start: CGPoint(x: winRect.minX, y: winRect.maxY),
            end: CGPoint(x: winRect.maxX, y: winRect.minY),
            options: []
        )
    }

    // 6.3 视窗顶栏冰晶微圆点（避开超椭圆转角，稳居水平玻璃顶栏，仅 >= 48px 精细渲染）
    let sideBezel = isMicro ? winW * 0.046 : winW * 0.038
    let topBezel = isMicro ? sideBezel : winW * 0.078

    if !isMicro {
        let dotY = winRect.maxY - topBezel * 0.50
        let dotR = winW * 0.0115
        let dotStartX = winRect.minX + winRadius * 0.68
        let dotGap = winW * 0.035
        let dotAlphas: [CGFloat] = isLight ? [0.76, 0.54, 0.36] : [0.82, 0.58, 0.38]

        for i in 0..<3 {
            let cx = dotStartX + CGFloat(i) * dotGap
            let dRect = CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2)
            ctx.setFillColor(
                isLight
                    ? CGColor(srgbRed: 0.30, green: 0.45, blue: 0.72, alpha: dotAlphas[i])
                    : CGColor(srgbRed: 0.95, green: 0.98, blue: 1.0, alpha: dotAlphas[i])
            )
            ctx.fillEllipse(in: dRect)
        }
    }

    // 6.4 内嵌灵境壁纸画心 (The Aura Artwork Canvas)
    let artRect = CGRect(
        x: winRect.minX + sideBezel,
        y: winRect.minY + sideBezel,
        width: winW - sideBezel * 2,
        height: winH - sideBezel - topBezel
    )
    let artRadius = max(2.0, winRadius - sideBezel * 0.72)
    let artPath = continuousSquirclePath(in: artRect, cornerRadius: artRadius)

    ctx.saveGState()
    ctx.addPath(artPath)
    ctx.clip()

    let aw = artRect.width
    let ah = artRect.height

    // (a) 画心天空底色（深色星夜拂晓 vs 浅色晴空晨霞）
    let skyColors: [CGColor] = isLight ? [
        CGColor(srgbRed: 0.38, green: 0.68, blue: 0.97, alpha: 1.0),
        CGColor(srgbRed: 0.60, green: 0.78, blue: 0.99, alpha: 1.0),
        CGColor(srgbRed: 0.85, green: 0.73, blue: 0.96, alpha: 1.0)
    ] : [
        CGColor(srgbRed: 0.035, green: 0.060, blue: 0.19, alpha: 1.0),
        CGColor(srgbRed: 0.09, green: 0.14, blue: 0.39, alpha: 1.0),
        CGColor(srgbRed: 0.24, green: 0.14, blue: 0.44, alpha: 1.0)
    ]
    if let skyGrad = CGGradient(colorsSpace: colorSpace, colors: skyColors as CFArray, locations: [0.0, 0.56, 1.0]) {
        ctx.drawLinearGradient(
            skyGrad,
            start: CGPoint(x: artRect.midX, y: artRect.maxY),
            end: CGPoint(x: artRect.midX, y: artRect.minY),
            options: []
        )
    }

    // (b) 地平线晨曦暖金玫粉光晕（冷暖交融增强通透感）
    do {
        let dawnCenter = CGPoint(x: artRect.minX + aw * 0.68, y: artRect.minY + ah * 0.28)
        let dawnColors = (isLight ? [
            CGColor(srgbRed: 1.00, green: 0.90, blue: 0.58, alpha: 0.92),
            CGColor(srgbRed: 0.99, green: 0.58, blue: 0.76, alpha: 0.55),
            CGColor(srgbRed: 0.76, green: 0.56, blue: 0.94, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 1.0, green: 0.82, blue: 0.44, alpha: 0.86),
            CGColor(srgbRed: 0.96, green: 0.40, blue: 0.66, alpha: 0.50),
            CGColor(srgbRed: 0.46, green: 0.20, blue: 0.70, alpha: 0.0)
        ]) as CFArray
        if let dawnRad = CGGradient(colorsSpace: colorSpace, colors: dawnColors, locations: [0.0, 0.42, 1.0]) {
            ctx.drawRadialGradient(
                dawnRad,
                startCenter: dawnCenter, startRadius: 0,
                endCenter: dawnCenter, endRadius: aw * 0.56,
                options: []
            )
        }
    }

    // (c) 多层丝绸极光帷幕流带（灵动 S 波浪升腾汇聚向右上星芒，无生硬实线白边）
    ctx.saveGState()
    ctx.setBlendMode(isLight ? .normal : .screen)

    // 第一道后景幻紫洋红极光纱幕
    do {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: artRect.minX - aw * 0.08, y: artRect.minY + ah * 0.30))
        p.addCurve(
            to: CGPoint(x: artRect.maxX + aw * 0.08, y: artRect.minY + ah * 0.82),
            control1: CGPoint(x: artRect.minX + aw * 0.28, y: artRect.minY + ah * 0.96),
            control2: CGPoint(x: artRect.minX + aw * 0.66, y: artRect.minY + ah * 0.30)
        )
        p.addLine(to: CGPoint(x: artRect.maxX + aw * 0.08, y: artRect.maxY + ah * 0.08))
        p.addCurve(
            to: CGPoint(x: artRect.minX - aw * 0.08, y: artRect.minY + ah * 0.72),
            control1: CGPoint(x: artRect.minX + aw * 0.58, y: artRect.minY + ah * 0.74),
            control2: CGPoint(x: artRect.minX + aw * 0.24, y: artRect.maxY + ah * 0.16)
        )
        p.closeSubpath()

        ctx.saveGState()
        ctx.addPath(p)
        ctx.clip()
        let ribbon2Colors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.95, green: 0.48, blue: 0.80, alpha: 0.55),
            CGColor(srgbRed: 0.68, green: 0.48, blue: 0.98, alpha: 0.45),
            CGColor(srgbRed: 0.44, green: 0.64, blue: 0.98, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.96, green: 0.34, blue: 0.74, alpha: 0.66),
            CGColor(srgbRed: 0.64, green: 0.32, blue: 0.98, alpha: 0.52),
            CGColor(srgbRed: 0.32, green: 0.38, blue: 0.96, alpha: 0.0)
        ]
        if let g2 = CGGradient(colorsSpace: colorSpace, colors: ribbon2Colors as CFArray, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                g2,
                start: CGPoint(x: artRect.midX + aw * 0.08, y: artRect.minY + ah * 0.30),
                end: CGPoint(x: artRect.midX - aw * 0.12, y: artRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()
    }

    // 第二道主极光丝绸帷幕
    do {
        let startB = CGPoint(x: artRect.minX - aw * 0.06, y: artRect.minY + ah * 0.18)
        let endB = CGPoint(x: artRect.maxX + aw * 0.06, y: artRect.minY + ah * 0.76)
        let c1B = CGPoint(x: artRect.minX + aw * 0.26, y: artRect.minY + ah * 0.84)
        let c2B = CGPoint(x: artRect.minX + aw * 0.66, y: artRect.minY + ah * 0.20)

        let curtain = CGMutablePath()
        curtain.move(to: startB)
        curtain.addCurve(to: endB, control1: c1B, control2: c2B)
        curtain.addLine(to: CGPoint(x: artRect.maxX + aw * 0.06, y: artRect.maxY + ah * 0.04))
        curtain.addCurve(
            to: CGPoint(x: artRect.minX - aw * 0.06, y: artRect.minY + ah * 0.60),
            control1: CGPoint(x: artRect.minX + aw * 0.60, y: artRect.minY + ah * 0.64),
            control2: CGPoint(x: artRect.minX + aw * 0.22, y: artRect.maxY + ah * 0.12)
        )
        curtain.closeSubpath()

        ctx.saveGState()
        ctx.addPath(curtain)
        ctx.clip()
        let ribbon1Colors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.16, green: 0.90, blue: 0.84, alpha: 0.76),
            CGColor(srgbRed: 0.30, green: 0.76, blue: 1.00, alpha: 0.56),
            CGColor(srgbRed: 0.58, green: 0.62, blue: 1.00, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.18, green: 0.96, blue: 0.82, alpha: 0.90),
            CGColor(srgbRed: 0.16, green: 0.74, blue: 0.99, alpha: 0.62),
            CGColor(srgbRed: 0.48, green: 0.36, blue: 0.98, alpha: 0.0)
        ]
        if let g1 = CGGradient(colorsSpace: colorSpace, colors: ribbon1Colors as CFArray, locations: [0.0, 0.44, 1.0]) {
            ctx.drawLinearGradient(
                g1,
                start: CGPoint(x: artRect.midX, y: artRect.minY + ah * 0.24),
                end: CGPoint(x: artRect.midX, y: artRect.maxY * 0.98),
                options: []
            )
        }
        ctx.restoreGState()

        // 第三道极光核心柔光窄带
        let coreBand = CGMutablePath()
        coreBand.move(to: startB)
        coreBand.addCurve(to: endB, control1: c1B, control2: c2B)
        coreBand.addLine(to: CGPoint(x: endB.x, y: endB.y + ah * 0.16))
        coreBand.addCurve(
            to: CGPoint(x: startB.x, y: startB.y + ah * 0.15),
            control1: CGPoint(x: c2B.x - aw * 0.02, y: c2B.y + ah * 0.18),
            control2: CGPoint(x: c1B.x - aw * 0.02, y: c1B.y + ah * 0.17)
        )
        coreBand.closeSubpath()

        ctx.saveGState()
        ctx.addPath(coreBand)
        ctx.clip()
        let coreColors: [CGColor] = isLight ? [
            CGColor(srgbRed: 0.90, green: 1.00, blue: 0.98, alpha: 0.82),
            CGColor(srgbRed: 0.80, green: 0.95, blue: 1.00, alpha: 0.38),
            CGColor(srgbRed: 0.84, green: 0.80, blue: 1.00, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.56, green: 1.0, blue: 0.92, alpha: 0.78),
            CGColor(srgbRed: 0.58, green: 0.90, blue: 1.0, alpha: 0.32),
            CGColor(srgbRed: 0.72, green: 0.65, blue: 1.0, alpha: 0.0)
        ]
        if let coreGrad = CGGradient(colorsSpace: colorSpace, colors: coreColors as CFArray, locations: [0.0, 0.48, 1.0]) {
            ctx.drawLinearGradient(
                coreGrad,
                start: CGPoint(x: artRect.midX, y: artRect.minY + ah * 0.24),
                end: CGPoint(x: artRect.midX - aw * 0.06, y: artRect.minY + ah * 0.74),
                options: []
            )
        }
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // (d) 远近双层流光山峦地平线剪影
    do {
        let farHill = CGMutablePath()
        farHill.move(to: CGPoint(x: artRect.minX, y: artRect.minY))
        farHill.addLine(to: CGPoint(x: artRect.minX, y: artRect.minY + ah * 0.20))
        farHill.addCurve(
            to: CGPoint(x: artRect.maxX, y: artRect.minY + ah * 0.30),
            control1: CGPoint(x: artRect.minX + aw * 0.36, y: artRect.minY + ah * 0.12),
            control2: CGPoint(x: artRect.minX + aw * 0.68, y: artRect.minY + ah * 0.40)
        )
        farHill.addLine(to: CGPoint(x: artRect.maxX, y: artRect.minY))
        farHill.closeSubpath()

        ctx.addPath(farHill)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.44, green: 0.60, blue: 0.88, alpha: 0.85)
                : CGColor(srgbRed: 0.10, green: 0.16, blue: 0.36, alpha: 0.80)
        )
        ctx.fillPath()
    }

    // 近景山脊 + 极光冰青轮廓光
    do {
        let nearRidgeTop = CGMutablePath()
        nearRidgeTop.move(to: CGPoint(x: artRect.minX, y: artRect.minY + ah * 0.25))
        nearRidgeTop.addCurve(
            to: CGPoint(x: artRect.maxX, y: artRect.minY + ah * 0.15),
            control1: CGPoint(x: artRect.minX + aw * 0.32, y: artRect.minY + ah * 0.34),
            control2: CGPoint(x: artRect.minX + aw * 0.66, y: artRect.minY + ah * 0.11)
        )

        let nearHill = CGMutablePath()
        nearHill.addPath(nearRidgeTop)
        nearHill.addLine(to: CGPoint(x: artRect.maxX, y: artRect.minY))
        nearHill.addLine(to: CGPoint(x: artRect.minX, y: artRect.minY))
        nearHill.closeSubpath()

        ctx.addPath(nearHill)
        ctx.setFillColor(
            isLight
                ? CGColor(srgbRed: 0.24, green: 0.38, blue: 0.70, alpha: 0.95)
                : CGColor(srgbRed: 0.032, green: 0.048, blue: 0.138, alpha: 0.96)
        )
        ctx.fillPath()

        strokePathWithLinearGradient(
            ctx,
            path: nearRidgeTop,
            lineWidth: max(0.8, aw * 0.011),
            colors: isLight ? [
                CGColor(srgbRed: 0.82, green: 0.99, blue: 1.00, alpha: 0.86),
                CGColor(srgbRed: 0.82, green: 0.88, blue: 1.00, alpha: 0.58),
                CGColor(srgbRed: 1.00, green: 0.86, blue: 0.74, alpha: 0.68)
            ] : [
                CGColor(srgbRed: 0.36, green: 0.96, blue: 0.94, alpha: 0.58),
                CGColor(srgbRed: 0.56, green: 0.68, blue: 1.0, alpha: 0.32),
                CGColor(srgbRed: 0.98, green: 0.68, blue: 0.52, alpha: 0.36)
            ],
            locations: [0.0, 0.55, 1.0],
            start: CGPoint(x: artRect.minX, y: artRect.minY),
            end: CGPoint(x: artRect.maxX, y: artRect.minY),
            colorSpace: colorSpace
        )
    }

    ctx.restoreGState() // 结束 artPath 画心裁剪

    // 画心内嵌玻璃微边框
    ctx.addPath(artPath)
    ctx.setStrokeColor(
        isLight
            ? CGColor(srgbRed: 0.42, green: 0.58, blue: 0.86, alpha: 0.24)
            : CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.18)
    )
    ctx.setLineWidth(max(0.8, w * 0.0055))
    ctx.strokePath()

    // 6.5 视窗表面柔和 Liquid Glass 镜面掠光 (Soft Specular Glass Sheen)
    do {
        let sheenColors = [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: isLight ? 0.38 : 0.19),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: isLight ? 0.10 : 0.05),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
        ]
        if let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawLinearGradient(
                sheenGrad,
                start: CGPoint(x: winRect.minX, y: winRect.maxY),
                end: CGPoint(x: winRect.minX + winW * 0.58, y: winRect.minY + winH * 0.25),
                options: []
            )
        }
    }

    ctx.restoreGState() // 结束 winPath 裁剪

    // 6.6 主玻璃视窗高光折射倒角外描边 (Liquid Glass Rim Highlight)
    strokePathWithLinearGradient(
        ctx,
        path: winPath,
        lineWidth: max(1.1, w * (isMicro ? 0.024 : 0.015)),
        colors: isLight ? [
            CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.98),
            CGColor(srgbRed: 0.62, green: 0.86, blue: 1.00, alpha: 0.82),
            CGColor(srgbRed: 0.60, green: 0.68, blue: 0.96, alpha: 0.52),
            CGColor(srgbRed: 0.98, green: 0.76, blue: 0.90, alpha: 0.75)
        ] : [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.94),
            CGColor(srgbRed: 0.58, green: 0.94, blue: 1.0, alpha: 0.62),
            CGColor(srgbRed: 0.48, green: 0.54, blue: 0.96, alpha: 0.28),
            CGColor(srgbRed: 0.98, green: 0.70, blue: 0.88, alpha: 0.55)
        ],
        locations: [0.0, 0.35, 0.70, 1.0],
        start: CGPoint(x: winRect.minX, y: winRect.maxY),
        end: CGPoint(x: winRect.maxX, y: winRect.minY),
        colorSpace: colorSpace
    )

    // 7. 破框而出的灵境光学星芒 (Aura Prism Sparkle) —— 纤细锐利腰线 + 棱镜微渐变
    do {
        let starCenter = CGPoint(
            x: winRect.maxX - winW * (isMicro ? 0.13 : 0.095),
            y: winRect.maxY - winH * (isMicro ? 0.15 : 0.115)
        )
        let armX = w * (isMicro ? 0.12 : 0.098)
        let armY = armX * 1.18
        let waist = armX * 0.155

        // 星芒多层弥散光晕
        ctx.saveGState()
        ctx.setBlendMode(isLight ? .normal : .screen)
        let haloColors = (isLight ? [
            CGColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.75),
            CGColor(srgbRed: 0.36, green: 0.82, blue: 1.00, alpha: 0.32),
            CGColor(srgbRed: 0.62, green: 0.52, blue: 1.00, alpha: 0.0)
        ] : [
            CGColor(srgbRed: 0.90, green: 0.99, blue: 1.0, alpha: 0.85),
            CGColor(srgbRed: 0.38, green: 0.88, blue: 1.0, alpha: 0.34),
            CGColor(srgbRed: 0.62, green: 0.46, blue: 1.0, alpha: 0.0)
        ]) as CFArray
        if let haloRad = CGGradient(colorsSpace: colorSpace, colors: haloColors, locations: [0.0, 0.42, 1.0]) {
            ctx.drawRadialGradient(
                haloRad,
                startCenter: starCenter, startRadius: 0,
                endCenter: starCenter, endRadius: armY * 1.95,
                options: []
            )
        }
        ctx.restoreGState()

        // 主星芒实体（纤细锐利棱镜高光渐变 + 悬浮微投影）
        let starPath = fourPointStarPath(center: starCenter, armX: armX, armY: armY, waist: waist)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.009),
            blur: w * 0.024,
            color: isLight
                ? CGColor(srgbRed: 0.14, green: 0.32, blue: 0.68, alpha: 0.44)
                : CGColor(srgbRed: 0.03, green: 0.09, blue: 0.28, alpha: 0.62)
        )
        ctx.addPath(starPath)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(starPath)
        ctx.clip()
        let starGradColors = [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            CGColor(srgbRed: 0.88, green: 0.98, blue: 1.0, alpha: 0.98),
            CGColor(srgbRed: 0.96, green: 0.90, blue: 1.0, alpha: 0.95)
        ]
        if let starGrad = CGGradient(colorsSpace: colorSpace, colors: starGradColors as CFArray, locations: [0.0, 0.6, 1.0]) {
            ctx.drawLinearGradient(
                starGrad,
                start: CGPoint(x: starCenter.x - armX * 0.5, y: starCenter.y + armY),
                end: CGPoint(x: starCenter.x + armX * 0.5, y: starCenter.y - armY),
                options: []
            )
        }
        ctx.restoreGState()

        // 伴生小星芒（仅非微型尺寸绘制，营造星光呼吸律动）
        if !isMicro {
            let subCenter = CGPoint(
                x: starCenter.x - armX * 1.15,
                y: starCenter.y - armY * 0.58
            )
            let subPath = fourPointStarPath(
                center: subCenter,
                armX: armX * 0.34,
                armY: armY * 0.34,
                waist: waist * 0.36
            )
            ctx.saveGState()
            if isLight {
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -w * 0.005),
                    blur: w * 0.014,
                    color: CGColor(srgbRed: 0.14, green: 0.32, blue: 0.68, alpha: 0.36)
                )
            }
            ctx.addPath(subPath)
            ctx.setFillColor(
                isLight
                    ? CGColor(srgbRed: 0.96, green: 0.99, blue: 1.0, alpha: 0.96)
                    : CGColor(srgbRed: 0.88, green: 0.99, blue: 1.0, alpha: 0.92)
            )
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    ctx.restoreGState() // 结束主超椭圆背板裁剪

    // 8. 背板外缘顶部金属玻璃高光倒角
    strokePathWithLinearGradient(
        ctx,
        path: bgPath,
        lineWidth: max(1.0, w * (isMicro ? 0.022 : 0.013)),
        colors: isLight ? [
            CGColor(srgbRed: 0.66, green: 0.80, blue: 0.96, alpha: 0.62),
            CGColor(srgbRed: 0.56, green: 0.72, blue: 0.95, alpha: 0.50),
            CGColor(srgbRed: 0.74, green: 0.62, blue: 0.92, alpha: 0.58)
        ] : [
            CGColor(srgbRed: 0.88, green: 0.96, blue: 1.0, alpha: 0.52),
            CGColor(srgbRed: 0.45, green: 0.62, blue: 0.98, alpha: 0.20),
            CGColor(srgbRed: 0.72, green: 0.42, blue: 0.88, alpha: 0.28)
        ],
        locations: [0.0, 0.5, 1.0],
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        colorSpace: colorSpace
    )

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)

// 1. 生成浏览器扩展紧凑高清图标集 (16 / 32 / 48 / 128)
let extIconDir = root.appendingPathComponent("extension/icons", isDirectory: true)
try? fm.createDirectory(at: extIconDir, withIntermediateDirectories: true)
for sz in [16, 32, 48, 128] {
    if let png = renderIcon(size: sz, mode: .compactBadge) {
        try png.write(to: extIconDir.appendingPathComponent("icon\(sz).png"))
    }
}

// 2. 生成深色系（默认）与浅色系两套 macOS .icns 应用图标及官方高清展示图
let resDir = root.appendingPathComponent("assets", isDirectory: true)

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

func buildIconAssets(palette: IconColorPalette, icnsName: String, logoName: String) throws {
    let iconsetDir = resDir.appendingPathComponent("\(icnsName).iconset", isDirectory: true)
    try? fm.removeItem(at: iconsetDir)
    try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

    for (name, px) in iconSpecs {
        if let png = renderIcon(size: px, mode: .macOSApp, palette: palette) {
            try png.write(to: iconsetDir.appendingPathComponent(name))
        }
    }

    if let readmeLogo = renderIcon(size: 512, mode: .macOSApp, palette: palette) {
        try readmeLogo.write(to: resDir.appendingPathComponent(logoName))
    }

    let icnsOutput = resDir.appendingPathComponent("\(icnsName).icns")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsOutput.path]
    try proc.run()
    proc.waitUntilExit()
    try? fm.removeItem(at: iconsetDir)
}

try buildIconAssets(palette: .dark, icnsName: "AppIcon", logoName: "AppLogo.png")
try buildIconAssets(palette: .light, icnsName: "AppIconLight", logoName: "AppLogoLight.png")
print("Successfully generated Liquid Glass dark & light AppIcon(.icns), AppLogo(.png), and extension icons.")
