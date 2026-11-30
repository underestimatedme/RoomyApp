// Generate the macOS icon from the same geometric mark used by the web shell.
import AppKit
let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:1) }
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x:CGFloat(pixels)/1024,y:CGFloat(pixels)/1024)
        let background=NSBezierPath(roundedRect:NSRect(x:64,y:64,width:896,height:896),xRadius:204,yRadius:204)
        NSGradient(starting:color(37,60,59),ending:color(16,28,35))!.draw(in:background,angle:-60)
        for rect in [NSRect(x:226,y:258,width:220,height:508),NSRect(x:480,y:258,width:282,height:284)] {
            NSGradient(starting:color(112,217,164),ending:color(209,250,155))!.draw(in:NSBezierPath(roundedRect:rect,xRadius:58,yRadius:58),angle:90)
        }
        let tile=NSBezierPath(roundedRect:NSRect(x:530,y:574,width:232,height:232),xRadius:58,yRadius:58)
        let rotation=AffineTransform(translationByX:646,byY:690)
        var transform=rotation; transform.rotate(byDegrees:-12); transform.translate(x:-646,y:-690)
        tile.transform(using:transform);color(228,249,237).setFill();tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        let suffix=scale==2 ? "@2x" : ""
        try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"\(out)/icon_\(size)x\(size)\(suffix).png"))
    }
}
