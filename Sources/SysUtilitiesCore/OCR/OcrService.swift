import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Outcome of an interactive region or fullscreen OCR capture.
public enum OcrOutcome: Sendable, Equatable {
    case success(text: String)
    case cancelled
    case noTextDetected
    case permissionDenied
    case failure(String)
}

/// Captures screen regions or full screens via macOS `screencapture` and extracts
/// English + Japanese text using Apple's `Vision` framework (`VNRecognizeTextRequest`).
public enum OcrService {
    /// Captures a user-selected screen region (`screencapture -i -x`) into a temporary PNG
    /// (without clobbering the clipboard) and runs English + Japanese Vision OCR.
    public static func captureRegionAndRecognize() async -> OcrOutcome {
        await captureAndRecognize(arguments: ["-i", "-x"])
    }

    /// Captures the active display (`screencapture -x -R ...`) silently into a temporary PNG
    /// and runs English + Japanese Vision OCR.
    public static func captureFullscreenAndRecognize(screenFrameCG: CGRect?) async -> OcrOutcome {
        var args = ["-x"]
        if let rect = screenFrameCG {
            let x = Int(rect.origin.x.rounded())
            let y = Int(rect.origin.y.rounded())
            let w = Int(rect.size.width.rounded())
            let h = Int(rect.size.height.rounded())
            args.append(contentsOf: ["-R", "\(x),\(y),\(w),\(h)"])
        } else {
            args.append("-m")
        }
        return await captureAndRecognize(arguments: args)
    }

    /// Converts Cocoa bottom-left `NSScreen.frame` into CoreGraphics top-left coordinates for `screencapture -R`.
    @MainActor
    public static func activeScreenCGRect() -> CGRect? {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen, let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }
        let frame = screen.frame
        let cgY = primaryHeight - frame.maxY
        return CGRect(x: frame.origin.x, y: cgY, width: frame.width, height: frame.height)
    }

    /// Recognizes English and Japanese text directly from a `CGImage`.
    ///
    /// Uses `.accurate` because Apple's `.fast` model only supports Latin scripts and cannot
    /// recognize Japanese (`ja-JP`).
    public static func recognizeText(in cgImage: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let lines: [String] = (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first?.string
        }
        return cleanOcrText(lines)
    }

    /// Joins OCR lines intelligently: inserts spaces between adjacent ASCII/Latin words
    /// while joining Japanese/CJK lines without artificial spaces.
    public static func cleanOcrText(_ rawLines: [String]) -> String {
        let lines = rawLines
            .flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var output = ""
        for line in lines {
            if let last = output.unicodeScalars.last,
               let first = line.unicodeScalars.first,
               isLatinWordChar(last),
               isLatinWordChar(first) {
                output.append(" ")
            }
            output.append(line)
        }
        return output
    }

    private static func isLatinWordChar(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
    }

    // MARK: - Subprocess Capture

    private static func captureAndRecognize(arguments: [String]) async -> OcrOutcome {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sysutilities-ocr-\(UUID().uuidString).png")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let captureStatus = await runScreencapture(arguments: arguments + [tempURL.path])

        // If screencapture did not write a file, check whether Screen Recording permission is missing.
        guard FileManager.default.fileExists(atPath: tempURL.path) else {
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess()
                return .permissionDenied
            }
            if captureStatus != 0 {
                return .cancelled
            }
            return .failure("No screen region captured")
        }

        guard let source = CGImageSourceCreateWithURL(tempURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return .failure("Could not decode captured screenshot")
        }

        return await Task.detached(priority: .userInitiated) {
            do {
                let text = try recognizeText(in: cgImage)
                return text.isEmpty ? .noTextDetected : .success(text: text)
            } catch {
                return .failure(error.localizedDescription)
            }
        }.value
    }

    private static func runScreencapture(arguments: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = arguments
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus)
                } catch {
                    continuation.resume(returning: -1)
                }
            }
        }
    }
}
