import Foundation

/// Noise-cancellation processor over one hop of mono 48 kHz float samples.
/// Injectable so `DspChain` stays unit-testable without loading native model weights.
public protocol DenoiseProcessing: AnyObject, Sendable {
    var hopSize: Int { get }
    func setAttenLimitDb(_ db: Float)
    /// Returns an enhanced hop, or `nil` on error (caller passes original audio through).
    func process(_ input: [Float]) -> [Float]?
    func reset()
}

/// Dynamically loaded bridge (`dlopen`/`dlsym`) to Rust's `libsotto_denoiser.dylib`
/// wrapping `DeepFilterNet3`. Keeps SwiftPM builds free of Rust static-linking flags.
public final class SottoDenoiserBridge: @unchecked Sendable {
    fileprivate typealias NewFn = @convention(c) () -> OpaquePointer?
    fileprivate typealias HopSizeFn = @convention(c) (OpaquePointer?) -> UInt32
    fileprivate typealias LatencySamplesFn = @convention(c) (OpaquePointer?) -> UInt32
    fileprivate typealias SetAttenLimDbFn = @convention(c) (OpaquePointer?, Float) -> Void
    fileprivate typealias ProcessFn = @convention(c) (OpaquePointer?, UnsafePointer<Float>?, UnsafeMutablePointer<Float>?) -> Int32
    fileprivate typealias ResetFn = @convention(c) (OpaquePointer?) -> Void
    fileprivate typealias FreeFn = @convention(c) (OpaquePointer?) -> Void

    public static let shared = SottoDenoiserBridge()

    public let loadedDylibPath: String?
    fileprivate let newFn: NewFn?
    fileprivate let hopSizeFn: HopSizeFn?
    fileprivate let latencySamplesFn: LatencySamplesFn?
    fileprivate let setAttenLimDbFn: SetAttenLimDbFn?
    fileprivate let processFn: ProcessFn?
    fileprivate let resetFn: ResetFn?
    fileprivate let freeFn: FreeFn?

    public var isAvailable: Bool {
        newFn != nil
            && hopSizeFn != nil
            && setAttenLimDbFn != nil
            && processFn != nil
            && resetFn != nil
            && freeFn != nil
    }

    private init() {
        var openedHandle: UnsafeMutableRawPointer?
        var openedPath: String?

        for candidate in Self.candidateDylibPaths() {
            if FileManager.default.fileExists(atPath: candidate),
               let handle = dlopen(candidate, RTLD_LAZY) {
                openedHandle = handle
                openedPath = candidate
                break
            }
        }

        loadedDylibPath = openedPath
        guard let handle = openedHandle else {
            newFn = nil
            hopSizeFn = nil
            latencySamplesFn = nil
            setAttenLimDbFn = nil
            processFn = nil
            resetFn = nil
            freeFn = nil
            return
        }

        newFn = dlsym(handle, "sotto_denoiser_new").map { unsafeBitCast($0, to: NewFn.self) }
        hopSizeFn = dlsym(handle, "sotto_denoiser_hop_size").map { unsafeBitCast($0, to: HopSizeFn.self) }
        latencySamplesFn = dlsym(handle, "sotto_denoiser_latency_samples").map { unsafeBitCast($0, to: LatencySamplesFn.self) }
        setAttenLimDbFn = dlsym(handle, "sotto_denoiser_set_atten_lim_db").map { unsafeBitCast($0, to: SetAttenLimDbFn.self) }
        processFn = dlsym(handle, "sotto_denoiser_process").map { unsafeBitCast($0, to: ProcessFn.self) }
        resetFn = dlsym(handle, "sotto_denoiser_reset").map { unsafeBitCast($0, to: ResetFn.self) }
        freeFn = dlsym(handle, "sotto_denoiser_free").map { unsafeBitCast($0, to: FreeFn.self) }
    }

    public static func candidateDylibPaths() -> [String] {
        var paths: [String] = []
        if let envPath = ProcessInfo.processInfo.environment["SOTTO_DENOISER_DYLIB"], !envPath.isEmpty {
            paths.append(envPath)
        }
        if let fwURL = Bundle.main.privateFrameworksURL {
            paths.append(fwURL.appendingPathComponent("libsotto_denoiser.dylib").path)
        }
        paths.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/Frameworks/libsotto_denoiser.dylib")
                .path
        )
        // Development repo fallback when running via `swift run` / `swift test`.
        let repoFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // NoiseCancelling
            .deletingLastPathComponent() // RaycastLikeCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Vendor/SottoDenoiser/target/release/libsotto_denoiser.dylib")
            .path
        paths.append(repoFallback)
        return paths
    }
}

/// DeepFilterNet3 denoiser backed by `libsotto_denoiser.dylib`.
public final class DFNDenoiser: DenoiseProcessing, @unchecked Sendable {
    private let bridge = SottoDenoiserBridge.shared
    private let handle: OpaquePointer

    public init?() {
        guard bridge.isAvailable,
              let newFn = bridge.newFn,
              let h = newFn() else {
            return nil
        }
        handle = h
    }

    deinit {
        bridge.freeFn?(handle)
    }

    public var hopSize: Int {
        Int(bridge.hopSizeFn?(handle) ?? 0)
    }

    public var latencySamples: Int {
        Int(bridge.latencySamplesFn?(handle) ?? 0)
    }

    public func setAttenLimitDb(_ db: Float) {
        bridge.setAttenLimDbFn?(handle, db)
    }

    public func process(_ input: [Float]) -> [Float]? {
        guard let processFn = bridge.processFn else { return nil }
        var out = [Float](repeating: 0, count: input.count)
        let rc = input.withUnsafeBufferPointer { ip in
            out.withUnsafeMutableBufferPointer { op in
                processFn(handle, ip.baseAddress, op.baseAddress)
            }
        }
        return rc == 0 ? out : nil
    }

    public func reset() {
        bridge.resetFn?(handle)
    }
}
