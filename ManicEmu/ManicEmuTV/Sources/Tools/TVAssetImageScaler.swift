//
//  TVAssetImageScaler.swift
//  ManicEmu
//
//  Created by Daiuno on 2026/11/18.
//  Copyright © 2026 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import ObjectiveC

/// Scales asset-catalog bitmaps to `sizeScale` so tvOS intrinsic image sizes match the enlarged layout.
enum TVAssetImageScaler {
    private struct ScaledCatalog {
        let asset: UIImageAsset
        let variants: [UIUserInterfaceStyle: UIImage]
    }

    private static var didInstall = false
    private static let cacheLock = NSLock()
    private static var catalogs: [String: ScaledCatalog] = [:]
    private static let lookupDepthKey = "TVAssetImageScaler.lookupDepth"
    private static let styles: [UIUserInterfaceStyle] = [.unspecified, .light, .dark]

    /// Exchange `imageNamed:inBundle:compatibleWithTraitCollection:` once, before any catalog image loads.
    static func install() {
        guard !didInstall else { return }
        let originalSelector = NSSelectorFromString("imageNamed:inBundle:compatibleWithTraitCollection:")
        let swizzledSelector = NSSelectorFromString("tv_assetImageNamed:inBundle:compatibleWithTraitCollection:")
        guard let originalMethod = class_getClassMethod(UIImage.self, originalSelector),
              let swizzledMethod = class_getClassMethod(UIImage.self, swizzledSelector) else { return }
        didInstall = true
        method_exchangeImplementations(originalMethod, swizzledMethod)
    }

    /// Rasterize catalog bitmaps and keep light/dark variants on a new asset. Symbols and animations pass through.
    fileprivate static func enlarge(_ image: UIImage?, name: String, bundle: Bundle?, traits: UITraitCollection?) -> UIImage? {
        guard let image else { return nil }
        if image.isSymbolImage { return image }
        if let frames = image.images, frames.count > 1 { return image }
        guard image.cgImage != nil, image.size.width > 0, image.size.height > 0 else { return image }

        let key = cacheKey(name: name, bundle: bundle)
        cacheLock.lock()
        let cached = catalogs[key]
        cacheLock.unlock()
        if let cached {
            return Self.styledImage(from: cached, traits: traits)
        }

        let catalog = makeCatalog(from: image, traits: traits)
        cacheLock.lock()
        let stored = catalogs[key] ?? catalog
        catalogs[key] = stored
        cacheLock.unlock()
        return Self.styledImage(from: stored, traits: traits)
    }

    private static func cacheKey(name: String, bundle: Bundle?) -> String {
        let bundleID = bundle?.bundleIdentifier ?? bundle?.bundlePath ?? "main"
        return bundleID + "\u{1f}" + name + "\u{1f}" + "\(rasterScale)"
    }

    /// Style plus the bitmap's display scale. A style-only trait has displayScale 0; on a 2x screen
    /// `UIImageAsset` then rewrites the point size. 1080p is 1x, so that rewrite changes nothing.
    private static func traits(style: UIUserInterfaceStyle, scale: CGFloat) -> UITraitCollection {
        UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: style),
            UITraitCollection(displayScale: scale)
        ])
    }

    private static func requestedStyle(from traits: UITraitCollection?) -> UIUserInterfaceStyle {
        if let traits {
            return traits.userInterfaceStyle
        }
        return UITraitCollection.current.userInterfaceStyle
    }

    private static func styledImage(from catalog: ScaledCatalog, traits: UITraitCollection?) -> UIImage {
        let style = requestedStyle(from: traits)
        if let image = catalog.variants[style] ?? catalog.variants[.unspecified] {
            return image
        }
        return catalog.asset.image(with: self.traits(style: style, scale: rasterScale))
    }

    private static func makeCatalog(from image: UIImage, traits callerTraits: UITraitCollection?) -> ScaledCatalog {
        let asset = UIImageAsset()
        var rasterized: [ObjectIdentifier: UIImage] = [:]
        var variants: [UIUserInterfaceStyle: UIImage] = [:]
        let requested = requestedStyle(from: callerTraits)
        // imageNamed already resolved this appearance at the correct point size. Don't ask the
        // asset again without a scale, or 4K hands back a different size.
        let sourceScale = image.scale > 0 ? image.scale : rasterScale
        for style in styles {
            let source = sourceImage(for: style, from: image, requested: requested, scale: sourceScale)
            let scaled = rasterizedImage(source, cache: &rasterized)
            let copy = detachedCopy(of: scaled)
            let outputScale = copy.scale > 0 ? copy.scale : rasterScale
            asset.register(copy, with: self.traits(style: style, scale: outputScale))
            variants[style] = copy
        }
        return ScaledCatalog(asset: asset, variants: variants)
    }

    private static func sourceImage(for style: UIUserInterfaceStyle, from image: UIImage, requested: UIUserInterfaceStyle, scale: CGFloat) -> UIImage {
        if style == requested {
            return image
        }
        let resolved = image.imageAsset?.image(with: traits(style: style, scale: scale)) ?? image
        guard !resolved.isSymbolImage, resolved.cgImage != nil else { return image }
        return resolved
    }

    private static func rasterizedImage(_ source: UIImage, cache: inout [ObjectIdentifier: UIImage]) -> UIImage {
        guard let cgImage = source.cgImage else { return source }
        let identity = ObjectIdentifier(cgImage)
        if let existing = cache[identity] { return existing }
        let scaled = rasterize(source)
        cache[identity] = scaled
        return scaled
    }

    /// Draw at `sizeScale` points and the screen's pixel scale, so later `scaled(toSize:)` does not multiply again.
    private static func rasterize(_ image: UIImage) -> UIImage {
        let pointSize = sizeScaled(image.size)
        guard pointSize.width > 0, pointSize.height > 0 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = rasterScale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: pointSize, format: format)
        // Template mode tints on draw. Draw the raw bitmap, then put the mode back on the result.
        let source = untintedDrawingImage(image)
        let rendered = renderer.image { context in
            context.cgContext.interpolationQuality = .high
            source.draw(in: CGRect(origin: .zero, size: pointSize))
        }
        return applyingSourceMetadata(rendered, from: image)
    }

    private static func untintedDrawingImage(_ image: UIImage) -> UIImage {
        guard image.renderingMode == .alwaysTemplate, let cgImage = image.cgImage else { return image }
        return UIImage(cgImage: cgImage, scale: image.scale, orientation: image.imageOrientation)
    }

    private static var rasterScale: CGFloat {
        if let scale = ApplicationSceneDelegate.applicationScene?.screen.scale, scale > 0 {
            return scale
        }
        let traitScale = UITraitCollection.current.displayScale
        if traitScale > 0 { return traitScale }
        let screenScale = UIScreen.main.scale
        return screenScale > 0 ? screenScale : 1
    }

    private static func applyingSourceMetadata(_ rendered: UIImage, from source: UIImage) -> UIImage {
        var image = rendered
        if image.renderingMode != source.renderingMode {
            image = image.withRenderingMode(source.renderingMode)
        }
        let insets = source.alignmentRectInsets
        guard insets != .zero else { return image }
        return image.withAlignmentRectInsets(UIEdgeInsets(
            top: insets.top * sizeScale,
            left: insets.left * sizeScale,
            bottom: insets.bottom * sizeScale,
            right: insets.right * sizeScale
        ))
    }

    /// Registration consumes the image's asset link, so each style gets its own wrapper around the same pixels.
    private static func detachedCopy(of image: UIImage) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        var copy = UIImage(cgImage: cgImage, scale: image.scale, orientation: image.imageOrientation)
        if copy.renderingMode != image.renderingMode {
            copy = copy.withRenderingMode(image.renderingMode)
        }
        let insets = image.alignmentRectInsets
        guard insets != .zero else { return copy }
        return copy.withAlignmentRectInsets(insets)
    }

    fileprivate static var lookupDepth: Int {
        get { (Thread.current.threadDictionary[lookupDepthKey] as? NSNumber)?.intValue ?? 0 }
        set { Thread.current.threadDictionary[lookupDepthKey] = NSNumber(value: newValue) }
    }
}

extension UIImage {
    /// Calls the system lookup, then enlarges the bitmap. Re-entrant calls return the system image unchanged.
    @objc(tv_assetImageNamed:inBundle:compatibleWithTraitCollection:)
    dynamic class func tv_assetImageNamed(_ name: String, in bundle: Bundle?, compatibleWith traitCollection: UITraitCollection?) -> UIImage? {
        if TVAssetImageScaler.lookupDepth > 0 {
            return tv_assetImageNamed(name, in: bundle, compatibleWith: traitCollection)
        }
        TVAssetImageScaler.lookupDepth += 1
        defer { TVAssetImageScaler.lookupDepth -= 1 }
        let image = tv_assetImageNamed(name, in: bundle, compatibleWith: traitCollection)
        return TVAssetImageScaler.enlarge(image, name: name, bundle: bundle, traits: traitCollection)
    }
}
