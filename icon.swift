import AppKit

// Usage: ./make-icon <output.iconset> [Brand.png]
// The production wordmark is supplied at 2x on a 3000 px transparent canvas.
private let sourceURL = URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "Brand.png")
private let logo = NSImage(contentsOf: sourceURL)!
private let ink = NSRect(x: logo.size.width * 615 / 3000, y: logo.size.height * 1231 / 3000,
                         width: logo.size.width * 1736 / 3000, height: logo.size.height * 533 / 3000)

private func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private func fill(_ path: NSBezierPath, _ palette: [Int], angle: CGFloat) {
    NSGradient(colors: palette.map { color($0) })!.draw(in: path, angle: angle)
}

private func shape(_ inset: CGFloat) -> NSBezierPath {
    let x = inset, z = 1024 - inset
    let r = (1024 - 2 * inset) * 0.31
    let t = r * 0.365
    let p = NSBezierPath()
    p.move(to: NSPoint(x: x+r, y:x))
    p.line(to: NSPoint(x:z-r,y:x))
    p.curve(to: NSPoint(x:z,y:x+r), controlPoint1: NSPoint(x:z-t,y:x), controlPoint2: NSPoint(x:z,y:x+t))
    p.line(to: NSPoint(x:z,y:z-r))
    p.curve(to: NSPoint(x:z-r,y:z), controlPoint1: NSPoint(x:z,y:z-t), controlPoint2: NSPoint(x:z-t,y:z))
    p.line(to: NSPoint(x:x+r,y:z))
    p.curve(to: NSPoint(x:x,y:z-r), controlPoint1: NSPoint(x:x+t,y:z), controlPoint2: NSPoint(x:x,y:z-t))
    p.line(to: NSPoint(x:x,y:x+r))
    p.curve(to: NSPoint(x:x+r,y:x), controlPoint1: NSPoint(x:x,y:x+t), controlPoint2: NSPoint(x:x+t,y:x))
    p.close()
    return p
}

private func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ tint: Int, _ alpha: CGFloat) {
    let grad = NSGradient(starting: color(tint, alpha), ending: color(tint, 0))!
    grad.draw(fromCenter:NSPoint(x:x,y:y), radius:0, toCenter:NSPoint(x:x,y:y), radius: radius, options: [])
}

private func render(_ px: Int) -> Data {
    let canvas = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:px, pixelsHigh:px,
        bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
        colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
    let g = NSGraphicsContext(bitmapImageRep:canvas)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = g
    g.shouldAntialias = true
    g.imageInterpolation = .high
    let scale = CGFloat(px)/1024, tiny = px <= 32, mini = px <= 64
    g.cgContext.clear(CGRect(x:0,y:0,width:px,height:px))
    g.cgContext.scaleBy(x:scale,y:scale)
    let edge:CGFloat = tiny ? 52 : (mini ? 73 : 100)
    let body = shape(edge)
    if !mini {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color(0x000000, 0.45)
        shadow.shadowOffset = NSSize(width:0,height:-14*scale)
        shadow.shadowBlurRadius = 23*scale
        shadow.set()
        color(0x121418).setFill()
        body.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    fill(body,[0xA2A4A9,0x3F434B,0x151619,0x696A6A,0x1F2024], angle:-58)
    fill(shape(edge + (tiny ? 18 : 5)), [0x34363C,0x17191E,0x101216,0x090A0C], angle:-76)
    NSGraphicsContext.saveGraphicsState()
    shape(edge+8).addClip()
    glow(314, 990, 648, 0x98A0AF, 0.12)
    glow(620, 250, 435, 0xE88A1C, 0.095)
    NSGraphicsContext.restoreGraphicsState()
    if !mini {
        let edgeLine = shape(edge+14)
        color(0xFFFFFF,0.055).setStroke()
        edgeLine.lineWidth = 2.2
        edgeLine.stroke()
    }

    // Wide wordmark and one continuous audio pulse that resolves into a check.
    let width:CGFloat = tiny ? 784 : (mini ? 688 : 608)
    let h = width * ink.height / ink.width
    let centerY:CGFloat = tiny ? 650 : 633
    let rect=NSRect(x:512-width/2, y:centerY-h/2, width:width, height:h)
    logo.draw(in: rect, from:ink, operation:.sourceOver, fraction:1)
    let wave = NSBezierPath()
    wave.lineCapStyle = .round
    wave.lineJoinStyle = .round
    wave.lineWidth = tiny ? 70 : (mini ? 53 : 44)
    let trace:[(CGFloat,CGFloat)]
    if tiny {
        trace = [(194,305),(310,305),(380,432),(466,218),(554,358),(627,283),(820,451)]
    } else {
        trace = [(230,355),(305,355),(343,414),(398,269),(468,460),(513,351),(571,351),(639,281),(793,447)]
    }
    for (i,a) in trace.enumerated() {
        let point = NSPoint(x:a.0,y:a.1)
        if i==0 { wave.move(to:point) } else { wave.line(to:point) }
    }
    if !mini {
        NSGraphicsContext.saveGraphicsState()
        let bloom=NSShadow()
        bloom.shadowColor=color(0xFF9F0A,0.42)
        bloom.shadowOffset = .zero
        bloom.shadowBlurRadius = 34*scale
        bloom.set()
        color(0xFFB952).setStroke()
        wave.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
    let ctx=g.cgContext
    ctx.saveGState()
    ctx.beginPath()
    for (i,a) in trace.enumerated() {
        let point = CGPoint(x:a.0,y:a.1)
        if i==0 { ctx.move(to:point) } else { ctx.addLine(to:point) }
    }
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(wave.lineWidth)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    NSGradient(colors:[color(0xFF992D),color(0xFFB952),color(0xFFE29D)])!
        .draw(from:NSPoint(x:452,y:222),to:NSPoint(x:548,y:486),options:[.drawsAfterEndingLocation,.drawsBeforeStartingLocation])
    ctx.restoreGState()
    return canvas.representation(using:.png,properties:[:])!
}

let output = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
for width in [16,32,128,256,512] {
    for scale in [1,2] {
        let name="icon_\(width)x\(width)" + (scale==1 ? "" : "@2x")
        try render(width*scale).write(to:output.appendingPathComponent(name+".png"))
    }
}
