import AppKit
import ImageIO
import UniformTypeIdentifiers

// Package the generated artwork into a classic macOS icon. No new artwork is
// painted here: only the outside mask, safe margin and Dock shadow are applied.
let args = CommandLine.arguments
if args.count != 3 { fatalError("Usage: Icon.swift artwork.png icon.png") }
let input = URL(fileURLWithPath: args[1]), output = URL(fileURLWithPath: args[2])
guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: 1024, height: 1024,
          bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { fatalError("Cannot read artwork or create RGBA canvas") }
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let mask = CGPath(roundedRect: rect, cornerWidth: 184, cornerHeight: 184, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 16,
    color: CGColor(srgbRed: 0, green: 0.04, blue: 0.1, alpha: 0.22))
context.addPath(mask); context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fillPath()
context.restoreGState()
context.addPath(mask); context.clip(); context.interpolationQuality = .high
context.draw(artwork, in: rect)
guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fatalError("Cannot create output PNG") }
CGImageDestinationAddImage(destination, image, nil)
if !CGImageDestinationFinalize(destination) { fatalError("Cannot write output PNG") }
