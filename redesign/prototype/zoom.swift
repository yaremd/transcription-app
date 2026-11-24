// Cuts the same region out of several 2x screenshots and stacks the pieces top
// to bottom, so a detail can be compared in light and dark at full pixel size.
//   zoom <out.png> <x> <y> <width> <height> <in.png> [<in.png> ...]
// The region is in window points, origin top-left; the captures are 2x.
import AppKit

let args = CommandLine.arguments
guard args.count >= 7,
      let x = Int(args[2]), let y = Int(args[3]), let w = Int(args[4]), let h = Int(args[5])
else {
    FileHandle.standardError.write("usage: zoom <out> <x> <y> <w> <h> <in> [<in> ...]\n".data(using: .utf8)!)
    exit(1)
}
let region = CGRect(x: x * 2, y: y * 2, width: w * 2, height: h * 2)
let pieces: [CGImage] = args.dropFirst(6).compactMap { path in
    NSImage(contentsOfFile: path)?
        .cgImage(forProposedRect: nil, context: nil, hints: nil)?
        .cropping(to: region)
}
guard !pieces.isEmpty else {
    FileHandle.standardError.write("no readable input\n".data(using: .utf8)!)
    exit(1)
}
let gap = 10
let width = pieces.map(\.width).max()!
let height = pieces.map(\.height).reduce(0, +) + gap * (pieces.count - 1)
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.setFillColor(CGColor(red: 1, green: 0, blue: 0.6, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: width, height: height))
var top = height
for piece in pieces {
    top -= piece.height
    context.draw(piece, in: CGRect(x: 0, y: top, width: piece.width, height: piece.height))
    top -= gap
}
let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
print("\(width)x\(height) \(args[1])")
