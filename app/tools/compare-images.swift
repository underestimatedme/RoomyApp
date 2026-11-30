import AppKit

guard CommandLine.arguments.count == 4,
      let source = NSImage(contentsOfFile: CommandLine.arguments[1]),
      let implementation = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
    fputs("usage: compare-images SOURCE IMPLEMENTATION OUTPUT\n", stderr)
    exit(2)
}

let column = NSSize(width: 1487, height: 1058)
let canvas = NSImage(size: NSSize(width: column.width * 2, height: column.height))

func fit(_ image: NSImage, into rect: NSRect) -> NSRect {
    let scale = min(rect.width / image.size.width, rect.height / image.size.height)
    let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
    return NSRect(x: rect.minX + (rect.width - size.width) / 2,
                  y: rect.minY + (rect.height - size.height) / 2,
                  width: size.width, height: size.height)
}

canvas.lockFocus()
NSColor.black.setFill()
NSRect(origin: .zero, size: canvas.size).fill()
source.draw(in: fit(source, into: NSRect(x: 0, y: 0, width: column.width, height: column.height)))
implementation.draw(in: fit(implementation, into: NSRect(x: column.width, y: 0, width: column.width, height: column.height)))
NSColor.white.withAlphaComponent(0.18).setFill()
NSRect(x: column.width - 1, y: 0, width: 2, height: column.height).fill()
canvas.unlockFocus()

guard let tiff = canvas.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .atomic)
