// Crops a region out of a screenshot, for looking at details up close.
//   swift crop.swift <in.png> <out.png> <x> <y> <width> <height>   (pixels, origin top-left)
import AppKit

let args = CommandLine.arguments
guard args.count == 7,
      let image = NSImage(contentsOfFile: args[1]),
      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let x = Int(args[3]), let y = Int(args[4]), let w = Int(args[5]), let h = Int(args[6]),
      let cropped = cg.cropping(to: CGRect(x: x, y: y, width: w, height: h))
else {
    FileHandle.standardError.write("usage: crop <in> <out> <x> <y> <w> <h>\n".data(using: .utf8)!)
    exit(1)
}
let rep = NSBitmapImageRep(cgImage: cropped)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
print("\(cropped.width)x\(cropped.height) \(args[2])")
