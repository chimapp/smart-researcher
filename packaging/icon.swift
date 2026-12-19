import CoreGraphics
import Foundation
import ImageIO

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
  CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}
for size in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let px = size * scale
    let c = CGContext(
      data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ col: CGColor) {
      c.addPath(
        CGPath(
          roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r,
          transform: nil))
      c.setFillColor(col)
      c.fillPath()
    }
    box(89, 89, 846, 846, 195, rgb(17, 83, 73))
    c.clip(to: CGRect(x: 89, y: 89, width: 846, height: 846))
    let ivory = rgb(250, 245, 224)
    box(253, 294, 105, 457, 25, ivory)
    box(384, 294, 128, 410, 25, rgb(151, 219, 188))
    box(402, 360, 92, 22, 8, rgb(17, 83, 73))
    c.translateBy(x: 665, y: 294)
    c.rotate(by: 0.29)
    box(0, 0, 109, 465, 24, rgb(247, 186, 98))
    box(17, 350, 75, 20, 7, rgb(17, 83, 73))
    let file = ".build/AppIcon.iconset/icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    let dest = CGImageDestinationCreateWithURL(
      URL(fileURLWithPath: file) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, c.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
  }
}

func chunk(_ name: String, _ data: Data) -> Data {
  var count = UInt32(8 + data.count).bigEndian
  return Data(name.utf8) + withUnsafeBytes(of: &count) { Data($0) } + data
}
var icons = Data()
for (name, file) in [
  ("icp4", "16x16"), ("icp5", "32x32"), ("ic11", "16x16@2x"), ("ic12", "32x32@2x"),
  ("ic07", "128x128"), ("ic08", "256x256"), ("ic09", "512x512"), ("ic10", "512x512@2x"),
] {
  icons += chunk(
    name, try Data(contentsOf: URL(fileURLWithPath: ".build/AppIcon.iconset/icon_" + file + ".png"))
  )
}
try chunk("icns", icons).write(to: URL(fileURLWithPath: ".build/AppIcon.icns"))
