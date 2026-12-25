import Foundation
import Vision
import ImageIO

struct OCRBox: Encodable {
    let text: String
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

struct OCRResult: Encodable {
    let path: String
    let boxes: [OCRBox]
}

func recognizeImage(at path: String) -> OCRResult {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        return OCRResult(path: path, boxes: [])
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    request.usesLanguageCorrection = false
    request.minimumTextHeight = 0.012

    let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
    do {
        try handler.perform([request])
    } catch {
        return OCRResult(path: path, boxes: [])
    }
    var boxes: [OCRBox] = []
    for obs in request.results ?? [] {
        guard let cand = obs.topCandidates(1).first else { continue }
        let t = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { continue }
        let bb = obs.boundingBox
        let cx = Double(bb.origin.x + bb.size.width * 0.5)
        let cy = 1.0 - Double(bb.origin.y + bb.size.height * 0.5)
        boxes.append(OCRBox(text: t, x: cx, y: cy, w: Double(bb.size.width), h: Double(bb.size.height)))
    }
    return OCRResult(path: path, boxes: boxes)
}

var paths: [String] = Array(CommandLine.arguments.dropFirst())
if paths.isEmpty {
    while let line = readLine() {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            paths.append(trimmed)
        }
    }
}

let lock = NSLock()
let encoder = JSONEncoder()
let concurrency = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
let sem = DispatchSemaphore(value: concurrency)
let group = DispatchGroup()

for path in paths {
    sem.wait()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        defer {
            sem.signal()
            group.leave()
        }
        autoreleasepool {
            let res = recognizeImage(at: path)
            if let data = try? encoder.encode(res), let line = String(data: data, encoding: .utf8) {
                lock.lock()
                print(line)
                lock.unlock()
            }
        }
    }
}
group.wait()
