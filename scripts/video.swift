// Arma el video con los cuadros y el guion que deja ShowcaseFilmTests (ver scripts/imagenes.sh).
// Uso: video <carpeta de cuadros> <ícono> <salida.mp4>
import AppKit
import AVFoundation

struct Script: Codable {
    struct Shot: Codable { var at: Double, file: String, fades: Bool }
    struct Title: Codable { var at: Double, text: String }
    struct Pointer: Codable { var at: Double, x: Double, y: Double, clicks: Bool }
    struct Camera: Codable { var at: Double, x: Double, y: Double, zoom: Double }
    var width: Double, height: Double, length: Double
    var shots: [Shot], titles: [Title], pointers: [Pointer], cameras: [Camera], ending: [String]
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1]), output = URL(fileURLWithPath: CommandLine.arguments[3])
let script = try JSONDecoder().decode(Script.self, from: Data(contentsOf: folder.appendingPathComponent("guion.json")))
let icon = NSImage(contentsOfFile: CommandLine.arguments[2])!
let canvas = CGSize(width: 2560, height: 1440), rate = 30.0, ending = 3.2, fade = 0.3
let place = CGRect(x: (canvas.width - 2100) / 2, y: 62, width: 2100, height: 2100 * script.height / script.width)
let honey = NSColor(srgbRed: 0.96, green: 0.72, blue: 0.24, alpha: 1), paper = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 1)

func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

var loaded: [String: CGImage] = [:], recent: [String] = []
func image(_ file: String) -> CGImage {
    if let known = loaded[file] { return known }
    let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(file) as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)!
    loaded[file] = image; recent.append(file)
    if recent.count > 3 { loaded[recent.removeFirst()] = nil }
    return image
}

func write(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, center: CGPoint, alpha: Double) {
    guard alpha > 0 else { return }
    let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .kern: -size * 0.02,
                                                             .foregroundColor: color.withAlphaComponent(alpha)])
    let box = line.size()
    line.draw(at: CGPoint(x: center.x - box.width / 2, y: center.y - box.height / 2))
}

/// Cómo se ve el instante `t`.
func draw(_ t: Double, in context: CGContext) {
    context.setFillColor(CGColor(srgbRed: 0.04, green: 0.035, blue: 0.027, alpha: 1))
    context.fill(CGRect(origin: .zero, size: canvas))
    let glow = CGGradient(colorsSpace: nil, colors: [honey.withAlphaComponent(0.20).cgColor, honey.withAlphaComponent(0).cgColor] as CFArray, locations: nil)!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: canvas.width / 2, y: canvas.height), startRadius: 0,
                               endCenter: CGPoint(x: canvas.width / 2, y: canvas.height), endRadius: 1500, options: [])

    let leaving = ease((t - script.length) / 0.5), showing = ease(t / 0.4) * (1 - leaving)
    if showing > 0 {
        let moment = min(t, script.length)
        context.saveGState()
        context.setAlpha(showing)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let shape = CGPath(roundedRect: place, cornerWidth: 22, cornerHeight: 22, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -18), blur: 70, color: CGColor(gray: 0, alpha: 0.7))
        context.addPath(shape); context.setFillColor(CGColor(gray: 0.1, alpha: 1)); context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(shape); context.clip()

        // La cámara: cada cambio tarda 0,7 segundos.
        var view = (x: script.width / 2, y: script.height / 2, zoom: 1.0)
        for camera in script.cameras where camera.at <= moment {
            let k = ease((moment - camera.at) / 0.7)
            view = (mix(view.x, camera.x, k), mix(view.y, camera.y, k), mix(view.zoom, camera.zoom, k))
        }
        let scale = place.width / script.width * view.zoom, size = CGSize(width: script.width * scale, height: script.height * scale)
        let left = min(place.minX, max(place.maxX - size.width, place.midX - view.x * scale))
        let top = max(place.maxY, min(place.minY + size.height, place.midY + view.y * scale))
        let frame = CGRect(x: left, y: top - size.height, width: size.width, height: size.height)
        context.interpolationQuality = .high
        let index = script.shots.lastIndex { $0.at <= moment } ?? 0, shot = script.shots[index]
        let arrived = shot.fades && index > 0 ? ease((moment - shot.at) / fade) : 1
        if arrived < 1 { context.draw(image(script.shots[index - 1].file), in: frame) }
        context.saveGState(); context.setAlpha(arrived); context.draw(image(shot.file), in: frame); context.restoreGState()

        // El mouse: sale hacia cada punto 0,8 segundos antes, y se va después del último clic.
        if let first = script.pointers.first, let last = script.pointers.last {
            var spot = (x: first.x, y: first.y)
            for pointer in script.pointers.dropFirst() {
                let k = ease((moment - pointer.at + 0.8) / 0.75)
                spot = (mix(spot.x, pointer.x, k), mix(spot.y, pointer.y, k))
            }
            let tip = CGPoint(x: left + spot.x * scale, y: top - spot.y * scale), gone = ease((moment - last.at - 0.25) / 0.3)
            for click in script.pointers where click.clicks && moment >= click.at && moment < click.at + 0.4 {
                let k = (moment - click.at) / 0.4, radius = 14 + 46 * ease(k)
                context.setStrokeColor(honey.withAlphaComponent(1 - k).cgColor); context.setLineWidth(5)
                context.strokeEllipse(in: CGRect(x: tip.x - radius, y: tip.y - radius, width: radius * 2, height: radius * 2))
            }
            if gone < 1 {
                context.saveGState(); context.setAlpha(1 - gone)
                context.translateBy(x: tip.x, y: tip.y); context.scaleBy(x: 2.7, y: -2.7)
                let arrow = CGMutablePath()
                arrow.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 17), CGPoint(x: 4, y: 13.2), CGPoint(x: 6.8, y: 19.6), CGPoint(x: 9.6, y: 18.4),
                                         CGPoint(x: 6.9, y: 12.2), CGPoint(x: 12.2, y: 12.2)])
                arrow.closeSubpath()
                context.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.6))
                context.addPath(arrow); context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fillPath()
                context.setShadow(offset: .zero, blur: 0)
                context.addPath(arrow); context.setStrokeColor(CGColor(gray: 1, alpha: 1)); context.setLineWidth(1.4); context.setLineJoin(.round); context.strokePath()
                context.restoreGState()
            }
        }
        context.restoreGState()
        context.addPath(shape); context.setStrokeColor(CGColor(gray: 1, alpha: 0.14)); context.setLineWidth(2); context.strokePath()
        for (index, title) in script.titles.enumerated() {
            let next = index + 1 < script.titles.count ? script.titles[index + 1].at : .infinity
            write(title.text, size: 62, weight: .bold, color: paper, center: CGPoint(x: canvas.width / 2, y: (canvas.height + place.maxY) / 2 - 2),
                  alpha: ease((moment - title.at - (index == 0 ? 0 : 0.15)) / 0.25) * (1 - ease((moment - next) / 0.15)))
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }
    if leaving > 0 {
        let up = ease((t - script.length - 0.35) / 0.5), middle = canvas.width / 2
        context.saveGState(); context.setAlpha(up)
        icon.draw(in: CGRect(x: middle - 130, y: 790, width: 260, height: 260))
        context.restoreGState()
        write("Havebee", size: 150, weight: .heavy, color: paper, center: CGPoint(x: middle, y: 670), alpha: up)
        write(script.ending[0], size: 60, weight: .medium, color: paper.withAlphaComponent(0.7), center: CGPoint(x: middle, y: 530), alpha: up * 0.75)
        write(script.ending[1], size: 60, weight: .semibold, color: honey, center: CGPoint(x: middle, y: 430), alpha: up)
    }
}

try? FileManager.default.removeItem(at: output)
let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: canvas.width, AVVideoHeightKey: canvas.height,
    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: canvas.width, kCVPixelBufferHeightKey as String: canvas.height])
writer.shouldOptimizeForNetworkUse = true
writer.add(input)
guard writer.startWriting() else { fatalError("\(String(describing: writer.error))") }
writer.startSession(atSourceTime: .zero)
for frame in 0..<Int((script.length + ending) * rate) {
    autoreleasepool {
        while !input.isReadyForMoreMediaData { usleep(2000) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(Double(frame) / rate, in: context)
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate)))
    }
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { fatalError("\(String(describing: writer.error))") }
print("\(output.lastPathComponent): \(String(format: "%.1f", script.length + ending)) s")
