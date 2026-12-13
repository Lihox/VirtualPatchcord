// Рисует векторную иконку (кабель-патчкорд) в PNG 1024x1024: swift make_icon.swift out.png
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let bg = NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: 944, height: 944), xRadius: 210, yRadius: 210)
NSGradient(colors: [NSColor(red: 0.10, green: 0.16, blue: 0.32, alpha: 1), NSColor(red: 0.05, green: 0.08, blue: 0.16, alpha: 1)])!
    .draw(in: bg, angle: -90)

func port(_ x: CGFloat, _ y: CGFloat) {
    let r = NSBezierPath(roundedRect: NSRect(x: x - 80, y: y - 70, width: 160, height: 140), xRadius: 24, yRadius: 24)
    NSColor(white: 0.92, alpha: 1).setFill(); r.fill()
    NSColor(red: 0.2, green: 0.85, blue: 0.5, alpha: 1).setFill()
    for i in 0..<4 { NSBezierPath(rect: NSRect(x: x - 56 + CGFloat(i) * 30, y: y - 40, width: 14, height: 40)).fill() }
}

let cable = NSBezierPath()
cable.move(to: NSPoint(x: 260, y: 600))
cable.curve(to: NSPoint(x: 764, y: 600), controlPoint1: NSPoint(x: 330, y: 250), controlPoint2: NSPoint(x: 694, y: 250))
cable.lineWidth = 46; cable.lineCapStyle = .round
NSColor(red: 0.25, green: 0.65, blue: 1, alpha: 1).setStroke(); cable.stroke()
port(260, 640); port(764, 640)
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
