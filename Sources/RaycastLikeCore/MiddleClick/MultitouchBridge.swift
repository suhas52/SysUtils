import Foundation

/// C-ABI `MTPoint` matching Apple's private `MultitouchSupport.framework`.
@frozen
public struct MTPoint: Sendable {
    public var x: Float
    public var y: Float
}

/// C-ABI `MTVector` matching Apple's private `MultitouchSupport.framework`.
@frozen
public struct MTVector: Sendable {
    public var position: MTPoint
    public var velocity: MTPoint
}

/// C-ABI `MTTouch` layout matching `MultitouchSupport.framework` (`96` bytes on 64-bit macOS).
@frozen
public struct MTTouch: Sendable {
    public var frame: Int32
    public var timestamp: Double
    public var identifier: Int32
    public var stage: Int32
    public var fingerID: Int32
    public var handID: Int32
    public var normalizedVector: MTVector
    public var total: Float
    public var pressure: Float
    public var angle: Float
    public var majorAxis: Float
    public var minorAxis: Float
    public var absoluteVector: MTVector
    public var unknown14: Int32
    public var unknown15: Int32
    public var density: Float
}

/// Dynamic `dlopen`/`dlsym` bridge to macOS's private `MultitouchSupport.framework`.
final class MultitouchBridge: @unchecked Sendable {
    typealias MTDeviceRef = UnsafeMutableRawPointer
    typealias FrameCallback = @convention(c) (
        MTDeviceRef?,
        UnsafeRawPointer?,
        Int32,
        Double,
        Int32
    ) -> Void

    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFMutableArray>?
    private typealias RegisterCallbackFn = @convention(c) (MTDeviceRef, FrameCallback) -> Bool
    private typealias UnregisterCallbackFn = @convention(c) (MTDeviceRef, FrameCallback) -> Bool
    private typealias DeviceStartFn = @convention(c) (MTDeviceRef, Int32) -> Void
    private typealias DeviceStopFn = @convention(c) (MTDeviceRef) -> Void
    private typealias DeviceReleaseFn = @convention(c) (MTDeviceRef) -> Void

    static let shared = MultitouchBridge()

    private let createListFn: CreateListFn?
    private let registerFn: RegisterCallbackFn?
    private let unregisterFn: UnregisterCallbackFn?
    private let startFn: DeviceStartFn?
    private let stopFn: DeviceStopFn?
    private let releaseFn: DeviceReleaseFn?

    var isAvailable: Bool {
        createListFn != nil && registerFn != nil && unregisterFn != nil && startFn != nil && stopFn != nil && releaseFn != nil
    }

    private init() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            createListFn = nil
            registerFn = nil
            unregisterFn = nil
            startFn = nil
            stopFn = nil
            releaseFn = nil
            return
        }

        createListFn = dlsym(handle, "MTDeviceCreateList").map { unsafeBitCast($0, to: CreateListFn.self) }
        registerFn = dlsym(handle, "MTRegisterContactFrameCallback").map { unsafeBitCast($0, to: RegisterCallbackFn.self) }
        unregisterFn = dlsym(handle, "MTUnregisterContactFrameCallback").map { unsafeBitCast($0, to: UnregisterCallbackFn.self) }
        startFn = dlsym(handle, "MTDeviceStart").map { unsafeBitCast($0, to: DeviceStartFn.self) }
        stopFn = dlsym(handle, "MTDeviceStop").map { unsafeBitCast($0, to: DeviceStopFn.self) }
        releaseFn = dlsym(handle, "MTDeviceRelease").map { unsafeBitCast($0, to: DeviceReleaseFn.self) }
    }

    func activeDevices() -> [MTDeviceRef] {
        guard let createListFn,
              let cfArray = createListFn()?.takeRetainedValue() else {
            return []
        }
        let count = CFArrayGetCount(cfArray)
        var devices: [MTDeviceRef] = []
        devices.reserveCapacity(count)
        for idx in 0..<count {
            if let ptr = CFArrayGetValueAtIndex(cfArray, idx) {
                devices.append(UnsafeMutableRawPointer(mutating: ptr))
            }
        }
        return devices
    }

    func retain(_ device: MTDeviceRef) {
        _ = Unmanaged<AnyObject>.fromOpaque(device).retain()
    }

    func start(device: MTDeviceRef, callback: FrameCallback) {
        retain(device)
        _ = registerFn?(device, callback)
        startFn?(device, 0)
    }

    func stop(device: MTDeviceRef, callback: FrameCallback) {
        _ = unregisterFn?(device, callback)
        stopFn?(device)
        releaseFn?(device)
    }
}
