//
//  TVTopShelfCardRenderer.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/24.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit

/// Draws the Top Shelf cards. The system only accepts images, so the layout from the design is baked in here.
enum TVTopShelfCardRenderer {
    struct ImagePair {
        var image1x: UIImage
        var image2x: UIImage
    }

    /// Wide history card: aspect-fit cover, a title of at most two lines, star, and the two-line play time.
    static func historyCard(size: CGSize, title: String, subtitle: String, cover: UIImage, library: String) -> ImagePair {
        let resolved = cover.dominantBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        let background = darkened(resolved)
        return render(size: size) { canvas in
            let sx = canvas.width / 853
            let sy = canvas.height / 480
            let unit = min(sx, sy)
            background.setFill()
            UIRectFill(canvas)
            let slot = CGRect(x: 40 * sx, y: 60 * sy, width: 360 * unit, height: 360 * unit)
            let coverRect = aspectFit(cover.size, in: slot)
            clip(coverRect, radius: min(16 * unit, min(coverRect.width, coverRect.height) / 2)) {
                cover.draw(in: coverRect)
            }
            let textX = slot.maxX + 24 * sx
            let textWidth = canvas.width - textX - 40 * sx
            let titleFont = UIFont.systemFont(ofSize: 38 * sy, weight: .bold)
            let titleHeight = draw(title,
                                   in: CGRect(x: textX, y: 171 * sy, width: textWidth, height: titleFont.lineHeight * 2 + 2),
                                   font: titleFont,
                                   color: .white,
                                   maxLines: 2)
            // A second title line sits where the star used to be, so the play time moves down with it.
            let metaY = max(239 * sy, 171 * sy + titleHeight + 12 * sy)
            let starSide = 32 * unit
            drawSymbol("star.circle.fill",
                       fallback: "star.fill",
                       pointSize: starSide,
                       tint: UIColor.white.withAlphaComponent(0.5),
                       in: CGRect(x: textX, y: metaY, width: starSide, height: starSide))
            let subtitleY = metaY - 3 * sy
            draw(subtitle,
                 in: CGRect(x: textX + starSide + 8 * sx,
                            y: subtitleY,
                            width: textWidth - starSide - 8 * sx,
                            height: min(80 * sy, canvas.height - subtitleY)),
                 font: .systemFont(ofSize: 24 * sy, weight: .semibold),
                 color: UIColor.white.withAlphaComponent(0.5),
                 maxLines: 2)
            drawLibraryMark(library, unit: unit, in: canvas)
        }
    }

    /// Square history card, the same canvas as a library card. Cover keeps its own aspect ratio.
    /// The caption is only the relative play time, placed under the cover and inside the card.
    static func recentSquareCard(size: CGSize, caption: String, cover: UIImage, library: String) -> ImagePair {
        let resolved = cover.dominantBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        let background = darkened(resolved)
        return render(size: size) { canvas in
            let unit = min(canvas.width, canvas.height) / 480
            background.setFill()
            UIRectFill(canvas)
            let pad = 36 * unit
            let font = UIFont.systemFont(ofSize: 24 * unit, weight: .semibold)
            let gap = 16 * unit
            let captionHeight = font.lineHeight
            let maxCover = CGSize(width: canvas.width - pad * 2,
                                  height: canvas.height - pad * 2 - gap - captionHeight)
            let fitted = aspectFit(cover.size, in: CGRect(origin: .zero, size: maxCover)).size
            let groupHeight = fitted.height + gap + captionHeight
            let groupY = max(pad, (canvas.height - groupHeight) / 2)
            let coverRect = CGRect(x: (canvas.width - fitted.width) / 2,
                                   y: groupY,
                                   width: fitted.width,
                                   height: fitted.height)
            clip(coverRect, radius: min(16 * unit, min(coverRect.width, coverRect.height) / 2)) {
                cover.draw(in: coverRect)
            }
            draw(caption,
                 in: CGRect(x: pad, y: coverRect.maxY + gap, width: canvas.width - pad * 2, height: captionHeight),
                 font: font,
                 color: UIColor.white.withAlphaComponent(0.5),
                 maxLines: 1,
                 alignment: .center)
            drawLibraryMark(library, unit: unit, in: canvas)
        }
    }

    /// Mode card, matching the resting state of `ModeCardView`.
    static func libraryCard(size: CGSize,
                            title: String,
                            detail: String,
                            symbolName: String,
                            fallbackSymbol: String,
                            accent: UIColor) -> ImagePair {
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let background = R.Color.BackgroundSecondary.resolvedColor(with: dark)
        let titleColor = R.Color.LabelPrimary.resolvedColor(with: dark)
        let detailColor = titleColor.withAlphaComponent(0.5)
        let border = R.Color.Border.resolvedColor(with: dark)
        return render(size: size) { canvas in
            let unit = min(canvas.width, canvas.height) / 480
            background.setFill()
            UIRectFill(canvas)
            let well = CGRect(x: 36 * unit, y: 36 * unit, width: 124 * unit, height: 124 * unit)
            fillRounded(well, radius: 24 * unit, color: accent.withAlphaComponent(0.1))
            strokeRounded(well, radius: 24 * unit, width: 4 * unit, color: border)
            drawSymbol(symbolName,
                       fallback: fallbackSymbol,
                       pointSize: 60 * unit,
                       tint: accent,
                       in: well)
            let textWidth = canvas.width - 72 * unit
            draw(title,
                 in: CGRect(x: 36 * unit, y: 184 * unit, width: textWidth, height: 40 * unit),
                 font: .systemFont(ofSize: 30 * unit, weight: .medium),
                 color: titleColor,
                 maxLines: 1)
            draw(detail,
                 in: CGRect(x: 36 * unit, y: 228 * unit, width: textWidth, height: canvas.height - 264 * unit),
                 font: .systemFont(ofSize: 22 * unit, weight: .regular),
                 color: detailColor,
                 maxLines: 0)
        }
    }

    /// Library mark in the top-right corner. Same icon well as the mode card, drawn as a circle at 66pt.
    private static func drawLibraryMark(_ library: String, unit: CGFloat, in canvas: CGRect) {
        let side = 44 * unit
        let inset = 13 * unit
        guard side > 1, canvas.width > side + inset, canvas.height > side + inset else { return }
        let transfer = library == TopShelfSnapshot.transferLibrary
        let accent = (transfer ? R.Color.Indigo : R.Color.Green).forceStyle(.light)
        let well = IconWellView(side: side)
        well.apply(symbolName: transfer ? "iphone.case" : "externaldrive.fill",
                   fallback: transfer ? .iphone : .externaldriveFill,
                   accent: accent,
                   wellColor: accent.withAlphaComponent(0.1),
                   outline: .circle)
        well.renderMark(in: CGRect(x: canvas.width - inset - side,
                                   y: inset,
                                   width: side,
                                   height: side))
    }

    private static func render(size: CGSize, draw: (CGRect) -> Void) -> ImagePair {
        func image(scale: CGFloat) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                draw(CGRect(origin: .zero, size: size))
            }
        }
        return ImagePair(image1x: image(scale: 1), image2x: image(scale: 2))
    }

    /// Keep the cover color recognizable while leaving white text readable.
    private static func darkened(_ color: UIColor) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return UIColor(white: 0.12, alpha: 1)
        }
        return UIColor(hue: hue, saturation: min(saturation, 0.55), brightness: min(brightness * 0.45, 0.32), alpha: 1)
    }

    private static func fillRounded(_ rect: CGRect, radius: CGFloat, color: UIColor) {
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
    }

    private static func strokeRounded(_ rect: CGRect, radius: CGFloat, width: CGFloat, color: UIColor) {
        let inset = width / 2
        let path = UIBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: max(0, radius - inset))
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private static func clip(_ rect: CGRect, radius: CGFloat, draw: () -> Void) {
        UIGraphicsGetCurrentContext()?.saveGState()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).addClip()
        draw()
        UIGraphicsGetCurrentContext()?.restoreGState()
    }

    /// Fits the whole image in `rect`. A square slot no longer crops a wide or tall cover.
    private static func aspectFit(_ imageSize: CGSize, in rect: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, rect.width > 0, rect.height > 0 else { return rect }
        let scale = min(rect.width / imageSize.width, rect.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: rect.midX - size.width / 2,
                      y: rect.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    private static func drawSymbol(_ name: String, fallback: String, pointSize: CGFloat, tint: UIColor, in rect: CGRect) {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let image = (UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: fallback, withConfiguration: config))?
            .withTintColor(tint, renderingMode: .alwaysOriginal) else { return }
        let symbolRect = CGRect(x: rect.midX - image.size.width / 2,
                                y: rect.midY - image.size.height / 2,
                                width: image.size.width,
                                height: image.size.height)
        image.draw(in: symbolRect)
    }

    /// `maxLines` of 0 uses the whole rect. Returns the height actually occupied.
    @discardableResult
    private static func draw(_ text: String,
                             in rect: CGRect,
                             font: UIFont,
                             color: UIColor,
                             maxLines: Int,
                             alignment: NSTextAlignment = .left) -> CGFloat {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return 0 }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = maxLines == 1 ? .byTruncatingTail : .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let measured = attributed.boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin],
                                               context: nil)
        let lineLimit = maxLines > 0 ? ceil(font.lineHeight * CGFloat(maxLines) + 2) : rect.height
        let height = min(ceil(measured.height), lineLimit, rect.height)
        attributed.draw(with: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        context: nil)
        return height
    }
}
