import Foundation
import AppKit
import Combine
import CoreAudio
import UserNotifications

enum AudioDeviceTransportType: Hashable {
    case builtIn
    case usb
    case bluetooth
    case continuity
    case airPlay
    case virtual
    case external
    case unknown

    init(coreAudioTransportType: UInt32) {
        switch coreAudioTransportType {
        case kAudioDeviceTransportTypeBuiltIn:
            self = .builtIn
        case kAudioDeviceTransportTypeUSB:
            self = .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            self = .bluetooth
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            self = .continuity
        case kAudioDeviceTransportTypeAirPlay:
            self = .airPlay
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            self = .virtual
        case kAudioDeviceTransportTypeThunderbolt,
             kAudioDeviceTransportTypeHDMI,
             kAudioDeviceTransportTypeDisplayPort,
             kAudioDeviceTransportTypePCI,
             kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypeAVB:
            self = .external
        default:
            self = .unknown
        }
    }

    var isBluetooth: Bool {
        self == .bluetooth
    }

    var displayName: String {
        switch self {
        case .builtIn: return "内置"
        case .usb: return "USB"
        case .bluetooth: return "蓝牙"
        case .continuity: return "连续互通"
        case .airPlay: return "隔空播放"
        case .virtual: return "虚拟"
        case .external: return "外接"
        case .unknown: return "其他"
        }
    }

    var symbolName: String {
        switch self {
        case .builtIn: return "laptopcomputer"
        case .usb: return "cable.connector"
        case .bluetooth: return "headphones"
        case .continuity: return "iphone"
        case .airPlay: return "airplayaudio"
        case .virtual: return "waveform"
        case .external: return "cable.connector"
        case .unknown: return "mic.fill"
        }
    }

    var fallbackPriority: Int {
        switch self {
        case .builtIn: return 0
        case .usb: return 1
        case .external: return 2
        case .continuity: return 3
        case .airPlay: return 4
        case .unknown: return 5
        case .virtual: return 6
        case .bluetooth: return 99
        }
    }
}

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    let uid: String
    let transportType: AudioDeviceTransportType
}

class AudioDeviceManager: ObservableObject {
    @Published var isLocked: Bool = false {
        didSet {
            saveSettings()
        }
    }
    @Published var currentDeviceUID: String = ""
    @Published var lockedDeviceUID: String? {
        didSet {
            if let uid = lockedDeviceUID, !uid.isEmpty {
                if let device = availableDevices.first(where: { $0.uid == uid }) {
                    lockedDeviceName = device.name
                }
            } else {
                lockedDeviceName = nil
            }
            saveSettings()
        }
    }
    @Published var lockedDeviceName: String? {
        didSet {
            saveSettings()
        }
    }
    @Published var fallbackDeviceUID: String? {
        didSet {
            if let uid = fallbackDeviceUID, !uid.isEmpty {
                if let device = availableDevices.first(where: { $0.uid == uid }) {
                    fallbackDeviceName = device.name
                }
            } else {
                fallbackDeviceName = nil
            }
            saveSettings()
            if !isLoadingSettings && isLocked && isDeviceDisconnected {
                enforceActiveTargetDevice(sendNotification: false)
            }
        }
    }
    @Published var fallbackDeviceName: String? {
        didSet {
            saveSettings()
        }
    }
    @Published var availableDevices: [AudioDevice] = []
    @Published var selectedDeviceUID: String? {
        didSet {
            saveSettings()
        }
    }
    @Published var isDeviceDisconnected: Bool = false
    @Published var blockBluetoothInput: Bool = false {
        didSet {
            saveSettings()
            if !isLoadingSettings && blockBluetoothInput {
                enforceBluetoothInputProtection(sendNotification: false)
            }
        }
    }
    @Published var notificationsEnabled: Bool = true {
        didSet {
            saveSettings()
            if !isLoadingSettings && notificationsEnabled {
                requestNotificationPermission()
            }
        }
    }
    @Published var launchAtLogin: Bool = LoginItemManager.isEnabled
    @Published var didCopyLockedUID: Bool = false

    var lockedDeviceUIDDisplay: String {
        return lockedDeviceUID ?? ""
    }

    var currentDevice: AudioDevice? {
        availableDevices.first(where: { $0.uid == currentDeviceUID })
    }

    var currentDeviceName: String {
        currentDevice?.name ?? "—"
    }

    var activeFallbackDevice: AudioDevice? {
        guard let fallbackUID = fallbackDeviceUID,
              !fallbackUID.isEmpty,
              fallbackUID != lockedDeviceUID else {
            return nil
        }
        return availableDevices.first(where: { $0.uid == fallbackUID })
    }

    private nonisolated(unsafe) var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var defaultInputDevicePropertyAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private nonisolated(unsafe) var devicesPropertyAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private let userDefaults = UserDefaults.standard
    private let isLockedKey = "MicLockd.isLocked"
    private let lockedDeviceUIDKey = "MicLockd.lockedDeviceUID"
    private let lockedDeviceNameKey = "MicLockd.lockedDeviceName"
    private let fallbackDeviceUIDKey = "MicLockd.fallbackDeviceUID"
    private let fallbackDeviceNameKey = "MicLockd.fallbackDeviceName"
    private let selectedDeviceUIDKey = "MicLockd.selectedDeviceUID"
    private let blockBluetoothInputKey = "MicLockd.blockBluetoothInput"
    private let notificationsEnabledKey = "MicLockd.notificationsEnabled"

    private var isLoadingSettings = false
    private var isRestoringDefaultDevice = false
    private var lastNonBluetoothDeviceUID: String?
    private var lastRestoredNotificationDate: Date?
    private let restoredNotificationCooldown: TimeInterval = 3.0
    private var wakeRecheckWorkItem: DispatchWorkItem?

    init() {
        loadSettings()
        setupDevicesPropertyListener()
        setupDefaultInputDeviceListener()
        setupWakeObserver()
        updateCurrentDevice()
        refreshAvailableDevices(suppressNotifications: true)
        restoreLockingOnLaunch()
        if !isLocked && blockBluetoothInput {
            enforceBluetoothInputProtection(sendNotification: false)
        }
        if notificationsEnabled {
            requestNotificationPermission()
        }
    }

    deinit {
        removeDefaultInputDeviceListener()
        removeDevicesPropertyListener()
        removeWakeObserver()
    }

    func updateCurrentDevice() {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = defaultInputDevicePropertyAddress

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )

        if status == noErr && deviceID != kAudioObjectUnknown {
            currentDeviceUID = getDeviceUID(deviceID: deviceID)
        } else {
            currentDeviceUID = ""
        }
    }

    func getDeviceName(deviceID: AudioDeviceID) -> String {
        var name: Unmanaged<CFString>?
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size = UInt32(MemoryLayout<Unmanaged<CFString>>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &size,
            &name
        )

        if status == noErr, let cfString = name?.takeRetainedValue() {
            return cfString as String
        }
        return "设备 \(deviceID)"
    }

    func getDeviceUID(deviceID: AudioDeviceID) -> String {
        var uid: Unmanaged<CFString>?
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size = UInt32(MemoryLayout<Unmanaged<CFString>>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &size,
            &uid
        )

        if status == noErr, let cfString = uid?.takeRetainedValue() {
            return cfString as String
        }
        return ""
    }

    func getDeviceTransportType(deviceID: AudioDeviceID) -> AudioDeviceTransportType {
        var transportType: UInt32 = kAudioDeviceTransportTypeUnknown
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &size,
            &transportType
        )

        guard status == noErr else {
            return .unknown
        }
        return AudioDeviceTransportType(coreAudioTransportType: transportType)
    }

    private func deviceHasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &size
        )

        guard sizeStatus == noErr, size >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return false
        }

        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }

        let status = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &size,
            rawBuffer
        )

        guard status == noErr else {
            return false
        }

        let bufferListPointer = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    func refreshAvailableDevices(suppressNotifications: Bool = false) {
        var propertyAddress = devicesPropertyAddress

        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &size
        )

        guard status == noErr && size > 0 else {
            availableDevices = []
            checkLockedDeviceDisconnection(suppressNotifications: suppressNotifications)
            selectedDeviceUID = nil
            return
        }

        let deviceCount = Int(size) / MemoryLayout<AudioDeviceID>.size
        let deviceIDs = UnsafeMutablePointer<AudioDeviceID>.allocate(capacity: deviceCount)
        defer { deviceIDs.deallocate() }

        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &size,
            deviceIDs
        )

        guard status == noErr else {
            availableDevices = []
            checkLockedDeviceDisconnection(suppressNotifications: suppressNotifications)
            selectedDeviceUID = nil
            return
        }

        var devices: [AudioDevice] = []
        for i in 0..<deviceCount {
            let deviceID = deviceIDs[i]
            if deviceHasInputChannels(deviceID: deviceID) {
                let uid = getDeviceUID(deviceID: deviceID)
                guard !uid.isEmpty else { continue }
                let name = getDeviceName(deviceID: deviceID)
                let transportType = getDeviceTransportType(deviceID: deviceID)
                devices.append(AudioDevice(id: deviceID, name: name, uid: uid, transportType: transportType))
            }
        }

        availableDevices = devices.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        if let fallbackUID = fallbackDeviceUID,
           let fallbackDevice = availableDevices.first(where: { $0.uid == fallbackUID }) {
            fallbackDeviceName = fallbackDevice.name
        }

        updateCurrentDevice()
        if let current = currentDevice, !current.transportType.isBluetooth {
            lastNonBluetoothDeviceUID = current.uid
        }
        checkLockedDeviceDisconnection(suppressNotifications: suppressNotifications)

        if blockBluetoothInput {
            enforceBluetoothInputProtection(sendNotification: !suppressNotifications)
        }

        if isLocked, let lockedUID = lockedDeviceUID, !lockedUID.isEmpty {
            if availableDevices.contains(where: { $0.uid == lockedUID }) {
                selectedDeviceUID = lockedUID
            }
        } else if let savedSelectedUID = selectedDeviceUID, !savedSelectedUID.isEmpty,
                  let savedDevice = availableDevices.first(where: { $0.uid == savedSelectedUID }),
                  !(blockBluetoothInput && savedDevice.transportType.isBluetooth) {
            // Keep existing valid selection
        } else if !currentDeviceUID.isEmpty,
                  let current = availableDevices.first(where: { $0.uid == currentDeviceUID }),
                  !(blockBluetoothInput && current.transportType.isBluetooth) {
            selectedDeviceUID = currentDeviceUID
        } else if blockBluetoothInput, let preferred = preferredNonBluetoothDevice() {
            selectedDeviceUID = preferred.uid
        } else if let firstDevice = availableDevices.first {
            selectedDeviceUID = firstDevice.uid
        } else {
            selectedDeviceUID = nil
        }
    }

    func selectDevice(uid: String) {
        guard !isLocked else { return }
        guard let device = availableDevices.first(where: { $0.uid == uid }) else { return }
        guard !(blockBluetoothInput && device.transportType.isBluetooth) else { return }

        if setDefaultInputDevice(deviceID: device.id) {
            selectedDeviceUID = uid
            if !device.transportType.isBluetooth {
                lastNonBluetoothDeviceUID = uid
            }
            updateCurrentDevice()
        }
    }

    func selectFallbackDevice(uid: String?) {
        if let uid, !uid.isEmpty {
            fallbackDeviceUID = uid
        } else {
            fallbackDeviceUID = nil
        }
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLogin = LoginItemManager.isEnabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = LoginItemManager.setEnabled(enabled)
    }

    func copyDeviceUID(_ uid: String) {
        guard !uid.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(uid, forType: .string)
        didCopyLockedUID = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.didCopyLockedUID = false
        }
    }

    func setDefaultInputDevice(deviceID: AudioDeviceID) -> Bool {
        var deviceIDToSet = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = defaultInputDevicePropertyAddress

        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &deviceIDToSet
        )

        return status == noErr
    }

    func startLocking() {
        guard !isLocked else { return }

        let targetDevice: AudioDevice?
        if let selectedUID = selectedDeviceUID, !selectedUID.isEmpty {
            targetDevice = availableDevices.first(where: { $0.uid == selectedUID })
        } else if !currentDeviceUID.isEmpty {
            targetDevice = availableDevices.first(where: { $0.uid == currentDeviceUID })
        } else {
            targetDevice = availableDevices.first
        }

        guard let device = targetDevice else {
            print("没有可用的音频输入设备，无法锁定")
            return
        }

        updateCurrentDevice()
        if currentDeviceUID != device.uid {
            guard setDefaultInputDevice(deviceID: device.id) else {
                print("切换默认输入设备失败，取消锁定: \(device.name)")
                return
            }
            updateCurrentDevice()
        }

        if fallbackDeviceUID == device.uid {
            fallbackDeviceUID = nil
        }

        setupDefaultInputDeviceListener()
        selectedDeviceUID = device.uid
        lockedDeviceName = device.name
        lockedDeviceUID = device.uid
        isDeviceDisconnected = false
        isLocked = true
    }

    func stopLocking() {
        guard isLocked else { return }

        isLocked = false
        isDeviceDisconnected = false
        lockedDeviceUID = nil
        lockedDeviceName = nil
        updateCurrentDevice()

        if !currentDeviceUID.isEmpty,
           availableDevices.contains(where: { $0.uid == currentDeviceUID }) {
            selectedDeviceUID = currentDeviceUID
        } else if let selectedUID = selectedDeviceUID,
                  !availableDevices.contains(where: { $0.uid == selectedUID }) {
            selectedDeviceUID = availableDevices.first?.uid
        }
    }

    private func handleDefaultInputDeviceChanged() {
        updateCurrentDevice()

        guard !isRestoringDefaultDevice else { return }

        guard isLocked else {
            if blockBluetoothInput {
                if currentDevice == nil && !currentDeviceUID.isEmpty {
                    refreshAvailableDevices(suppressNotifications: false)
                }
                if let current = currentDevice, current.transportType.isBluetooth {
                    enforceBluetoothInputProtection(sendNotification: true)
                    return
                }
            }

            if let current = currentDevice {
                if !current.transportType.isBluetooth {
                    lastNonBluetoothDeviceUID = current.uid
                }
                selectedDeviceUID = current.uid
            }
            return
        }

        enforceActiveTargetDevice(sendNotification: true)
    }

    private func preferredNonBluetoothDevice(excluding excludedUID: String? = nil) -> AudioDevice? {
        if let lastUID = lastNonBluetoothDeviceUID,
           lastUID != excludedUID,
           let device = availableDevices.first(where: { $0.uid == lastUID && !$0.transportType.isBluetooth }) {
            return device
        }

        if let fallbackUID = fallbackDeviceUID,
           fallbackUID != excludedUID,
           let device = availableDevices.first(where: { $0.uid == fallbackUID && !$0.transportType.isBluetooth }) {
            return device
        }

        return availableDevices
            .filter { !$0.transportType.isBluetooth && $0.uid != excludedUID }
            .sorted { lhs, rhs in
                if lhs.transportType.fallbackPriority != rhs.transportType.fallbackPriority {
                    return lhs.transportType.fallbackPriority < rhs.transportType.fallbackPriority
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            .first
    }

    private func enforceBluetoothInputProtection(sendNotification: Bool) {
        guard blockBluetoothInput else { return }

        if isLocked {
            if !isDeviceDisconnected || activeFallbackDevice != nil {
                return
            }
        }

        guard let current = currentDevice, current.transportType.isBluetooth else { return }
        guard let replacement = preferredNonBluetoothDevice(excluding: current.uid) else { return }

        isRestoringDefaultDevice = true
        let success = setDefaultInputDevice(deviceID: replacement.id)
        updateCurrentDevice()
        isRestoringDefaultDevice = false

        guard success else { return }

        lastNonBluetoothDeviceUID = replacement.uid
        if !isLocked {
            selectedDeviceUID = replacement.uid
        }

        if sendNotification {
            let now = Date()
            if let lastDate = lastRestoredNotificationDate,
               now.timeIntervalSince(lastDate) < restoredNotificationCooldown {
                return
            }
            lastRestoredNotificationDate = now
            sendNotificationMessage(
                title: "已拦截蓝牙麦克风",
                body: "检测到系统切换至蓝牙设备「\(current.name)」，已自动切回「\(replacement.name)」以保持 A2DP 音质。"
            )
        }
    }

    private func enforceActiveTargetDevice(sendNotification: Bool) {
        guard isLocked, let lockedUID = lockedDeviceUID, !lockedUID.isEmpty else { return }

        if let lockedDevice = availableDevices.first(where: { $0.uid == lockedUID }) {
            guard currentDeviceUID != lockedDevice.uid else { return }
            restoreDefaultInputDevice(to: lockedDevice, isFallback: false, sendNotification: sendNotification)
            return
        }

        // Refresh once in case default-input changed before devices callback arrived
        refreshAvailableDevices(suppressNotifications: false)

        if let lockedDevice = availableDevices.first(where: { $0.uid == lockedUID }) {
            guard currentDeviceUID != lockedDevice.uid else { return }
            restoreDefaultInputDevice(to: lockedDevice, isFallback: false, sendNotification: sendNotification)
        } else if let fallbackDevice = activeFallbackDevice {
            guard currentDeviceUID != fallbackDevice.uid else { return }
            restoreDefaultInputDevice(to: fallbackDevice, isFallback: true, sendNotification: sendNotification)
        } else if blockBluetoothInput {
            enforceBluetoothInputProtection(sendNotification: sendNotification)
        }
    }

    private func restoreDefaultInputDevice(
        to device: AudioDevice,
        isFallback: Bool,
        sendNotification: Bool
    ) {
        isRestoringDefaultDevice = true
        let success = setDefaultInputDevice(deviceID: device.id)
        updateCurrentDevice()
        isRestoringDefaultDevice = false

        guard success else { return }

        if sendNotification {
            let now = Date()
            if let lastDate = lastRestoredNotificationDate,
               now.timeIntervalSince(lastDate) < restoredNotificationCooldown {
                return
            }
            lastRestoredNotificationDate = now
            let label = isFallback ? "备用设备" : "锁定的设备"
            let deviceName = isFallback ? device.name : (lockedDeviceName ?? device.name)
            sendNotificationMessage(
                title: "设备已恢复",
                body: "检测到默认输入设备被更改，已自动恢复为\(label)「\(deviceName)」。"
            )
        }
    }

    private func saveSettings() {
        guard !isLoadingSettings else { return }

        userDefaults.set(isLocked, forKey: isLockedKey)
        userDefaults.set(blockBluetoothInput, forKey: blockBluetoothInputKey)
        userDefaults.set(notificationsEnabled, forKey: notificationsEnabledKey)

        if let lockedUID = lockedDeviceUID, !lockedUID.isEmpty {
            userDefaults.set(lockedUID, forKey: lockedDeviceUIDKey)
        } else {
            userDefaults.removeObject(forKey: lockedDeviceUIDKey)
        }

        if let lockedName = lockedDeviceName {
            userDefaults.set(lockedName, forKey: lockedDeviceNameKey)
        } else {
            userDefaults.removeObject(forKey: lockedDeviceNameKey)
        }

        if let fallbackUID = fallbackDeviceUID, !fallbackUID.isEmpty {
            userDefaults.set(fallbackUID, forKey: fallbackDeviceUIDKey)
        } else {
            userDefaults.removeObject(forKey: fallbackDeviceUIDKey)
        }

        if let fallbackName = fallbackDeviceName {
            userDefaults.set(fallbackName, forKey: fallbackDeviceNameKey)
        } else {
            userDefaults.removeObject(forKey: fallbackDeviceNameKey)
        }

        if let selectedUID = selectedDeviceUID, !selectedUID.isEmpty {
            userDefaults.set(selectedUID, forKey: selectedDeviceUIDKey)
        } else {
            userDefaults.removeObject(forKey: selectedDeviceUIDKey)
        }
    }

    private func loadSettings() {
        isLoadingSettings = true
        defer { isLoadingSettings = false }

        isLocked = userDefaults.bool(forKey: isLockedKey)
        blockBluetoothInput = userDefaults.bool(forKey: blockBluetoothInputKey)

        if userDefaults.object(forKey: notificationsEnabledKey) != nil {
            notificationsEnabled = userDefaults.bool(forKey: notificationsEnabledKey)
        } else {
            notificationsEnabled = true
        }

        if let savedName = userDefaults.string(forKey: lockedDeviceNameKey) {
            lockedDeviceName = savedName
        }

        if let savedUID = userDefaults.string(forKey: lockedDeviceUIDKey), !savedUID.isEmpty {
            lockedDeviceUID = savedUID
        }

        if let savedFallbackName = userDefaults.string(forKey: fallbackDeviceNameKey) {
            fallbackDeviceName = savedFallbackName
        }

        if let savedFallbackUID = userDefaults.string(forKey: fallbackDeviceUIDKey), !savedFallbackUID.isEmpty {
            fallbackDeviceUID = savedFallbackUID
        }

        if let selectedUID = userDefaults.string(forKey: selectedDeviceUIDKey), !selectedUID.isEmpty {
            selectedDeviceUID = selectedUID
        }
    }

    private func restoreLockingOnLaunch() {
        guard isLocked else {
            isDeviceDisconnected = false
            return
        }

        guard let lockedUID = lockedDeviceUID, !lockedUID.isEmpty else {
            isLocked = false
            isDeviceDisconnected = false
            return
        }

        setupDefaultInputDeviceListener()

        guard let device = availableDevices.first(where: { $0.uid == lockedUID }) else {
            isDeviceDisconnected = true
            if let fallbackDevice = activeFallbackDevice, currentDeviceUID != fallbackDevice.uid {
                restoreDefaultInputDevice(to: fallbackDevice, isFallback: true, sendNotification: false)
            }
            print("保存的设备当前未连接，保持锁定状态等待设备重新连接")
            return
        }

        lockedDeviceName = device.name
        selectedDeviceUID = device.uid
        isDeviceDisconnected = false

        if currentDeviceUID != device.uid {
            restoreDefaultInputDevice(to: device, isFallback: false, sendNotification: false)
        }
    }

    private func checkLockedDeviceDisconnection(suppressNotifications: Bool = false) {
        guard isLocked, let lockedUID = lockedDeviceUID, !lockedUID.isEmpty else { return }

        if let device = availableDevices.first(where: { $0.uid == lockedUID }) {
            lockedDeviceName = device.name
            selectedDeviceUID = lockedUID

            if isDeviceDisconnected {
                isDeviceDisconnected = false
                setupDefaultInputDeviceListener()
                restoreDefaultInputDevice(to: device, isFallback: false, sendNotification: false)
                if !suppressNotifications {
                    sendNotificationMessage(
                        title: "设备已重新连接",
                        body: "锁定的音频输入设备「\(device.name)」已重新连接，已自动切换回该设备。"
                    )
                }
            } else if currentDeviceUID != lockedUID {
                restoreDefaultInputDevice(to: device, isFallback: false, sendNotification: false)
            }
        } else {
            let switchedFallback: AudioDevice?
            if let fallbackDevice = activeFallbackDevice, currentDeviceUID != fallbackDevice.uid {
                restoreDefaultInputDevice(to: fallbackDevice, isFallback: true, sendNotification: false)
                switchedFallback = fallbackDevice
            } else {
                switchedFallback = activeFallbackDevice
            }

            if !isDeviceDisconnected {
                isDeviceDisconnected = true
                if !suppressNotifications {
                    let deviceName = lockedDeviceName ?? "未知设备"
                    let body: String
                    if let fallback = switchedFallback {
                        body = "锁定的音频输入设备「\(deviceName)」已断开连接，已临时切换至备用设备「\(fallback.name)」，原设备重连后将自动切回。"
                    } else {
                        body = "锁定的音频输入设备「\(deviceName)」已断开连接，设备重新连接后将自动切换回该设备。"
                    }
                    sendNotificationMessage(title: "设备已断开连接", body: body)
                }
            }
        }
    }

    private func setupWakeObserver() {
        guard wakeObserver == nil else { return }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        }
    }

    private nonisolated func removeWakeObserver() {
        guard let observer = wakeObserver else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        wakeObserver = nil
    }

    private func handleSystemWake() {
        wakeRecheckWorkItem?.cancel()
        refreshAvailableDevices(suppressNotifications: true)
        if isLocked {
            enforceActiveTargetDevice(sendNotification: false)
        } else if blockBluetoothInput {
            enforceBluetoothInputProtection(sendNotification: false)
        }

        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshAvailableDevices(suppressNotifications: false)
                if self.isLocked {
                    self.enforceActiveTargetDevice(sendNotification: false)
                } else if self.blockBluetoothInput {
                    self.enforceBluetoothInputProtection(sendNotification: false)
                }
            }
        }
        wakeRecheckWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }

    private func setupDefaultInputDeviceListener() {
        guard defaultInputListenerBlock == nil else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.handleDefaultInputDeviceChanged()
            }
        }

        var address = defaultInputDevicePropertyAddress
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )

        if status == noErr {
            defaultInputListenerBlock = block
        } else {
            print("无法添加默认输入设备监听: \(status)")
        }
    }

    private nonisolated func removeDefaultInputDeviceListener() {
        guard let block = defaultInputListenerBlock else { return }
        var address = defaultInputDevicePropertyAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        defaultInputListenerBlock = nil
    }

    private func setupDevicesPropertyListener() {
        guard devicesListenerBlock == nil else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshAvailableDevices()
            }
        }

        var address = devicesPropertyAddress
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )

        if status == noErr {
            devicesListenerBlock = block
        } else {
            print("无法添加设备列表监听: \(status)")
        }
    }

    private nonisolated func removeDevicesPropertyListener() {
        guard let block = devicesListenerBlock else { return }
        var address = devicesPropertyAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        devicesListenerBlock = nil
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error = error {
                print("请求通知权限失败: \(error)")
            }
        }
    }

    private func sendNotificationMessage(title: String, body: String) {
        guard notificationsEnabled else { return }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )

            UNUserNotificationCenter.current().add(request) { error in
                if let error = error {
                    print("发送通知失败: \(error)")
                }
            }
        }
    }
}
