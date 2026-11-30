import Foundation
import Combine
import CoreAudio
import UserNotifications

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    let uid: String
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
    @Published var availableDevices: [AudioDevice] = []
    @Published var selectedDeviceUID: String? {
        didSet {
            saveSettings()
        }
    }
    @Published var isDeviceDisconnected: Bool = false

    var lockedDeviceUIDDisplay: String {
        return lockedDeviceUID ?? ""
    }

    var currentDeviceName: String {
        if let device = availableDevices.first(where: { $0.uid == currentDeviceUID }) {
            return device.name
        }
        return "—"
    }

    private nonisolated(unsafe) var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var devicesListenerBlock: AudioObjectPropertyListenerBlock?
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
    private let selectedDeviceUIDKey = "MicLockd.selectedDeviceUID"
    private var isLoadingSettings = false
    private var isRestoringDefaultDevice = false
    private var lastRestoredNotificationDate: Date?
    private let restoredNotificationCooldown: TimeInterval = 3.0

    init() {
        loadSettings()
        setupDevicesPropertyListener()
        setupDefaultInputDeviceListener()
        updateCurrentDevice()
        refreshAvailableDevices(suppressNotifications: true)
        restoreLockingOnLaunch()
        requestNotificationPermission()
    }

    deinit {
        removeDefaultInputDeviceListener()
        removeDevicesPropertyListener()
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
                devices.append(AudioDevice(id: deviceID, name: name, uid: uid))
            }
        }

        availableDevices = devices.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        updateCurrentDevice()
        checkLockedDeviceDisconnection(suppressNotifications: suppressNotifications)

        if isLocked, let lockedUID = lockedDeviceUID, !lockedUID.isEmpty {
            if availableDevices.contains(where: { $0.uid == lockedUID }) {
                selectedDeviceUID = lockedUID
            }
        } else if let savedSelectedUID = selectedDeviceUID, !savedSelectedUID.isEmpty,
                  availableDevices.contains(where: { $0.uid == savedSelectedUID }) {
            // Keep existing valid selection
        } else if !currentDeviceUID.isEmpty,
                  availableDevices.contains(where: { $0.uid == currentDeviceUID }) {
            selectedDeviceUID = currentDeviceUID
        } else if let firstDevice = availableDevices.first {
            selectedDeviceUID = firstDevice.uid
        } else {
            selectedDeviceUID = nil
        }
    }

    func selectDevice(uid: String) {
        guard !isLocked else { return }
        guard let device = availableDevices.first(where: { $0.uid == uid }) else { return }

        if setDefaultInputDevice(deviceID: device.id) {
            selectedDeviceUID = uid
            updateCurrentDevice()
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
            if !currentDeviceUID.isEmpty,
               availableDevices.contains(where: { $0.uid == currentDeviceUID }) {
                selectedDeviceUID = currentDeviceUID
            }
            return
        }

        guard let lockedUID = lockedDeviceUID, !lockedUID.isEmpty else { return }
        guard currentDeviceUID != lockedUID else { return }

        var targetDevice = availableDevices.first(where: { $0.uid == lockedUID })
        if targetDevice == nil {
            refreshAvailableDevices(suppressNotifications: false)
            targetDevice = availableDevices.first(where: { $0.uid == lockedUID })
        }

        guard let lockedDevice = targetDevice else { return }

        restoreDefaultInputDevice(to: lockedDevice, sendNotification: true)
    }

    private func restoreDefaultInputDevice(to device: AudioDevice, sendNotification: Bool) {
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
            let deviceName = lockedDeviceName ?? device.name
            sendNotificationMessage(
                title: "设备已恢复",
                body: "检测到默认输入设备被更改，已自动恢复为锁定的设备「\(deviceName)」。"
            )
        }
    }

    private func saveSettings() {
        guard !isLoadingSettings else { return }

        userDefaults.set(isLocked, forKey: isLockedKey)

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

        if let savedName = userDefaults.string(forKey: lockedDeviceNameKey) {
            lockedDeviceName = savedName
        }

        if let savedUID = userDefaults.string(forKey: lockedDeviceUIDKey), !savedUID.isEmpty {
            lockedDeviceUID = savedUID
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
            print("保存的设备当前未连接，保持锁定状态等待设备重新连接")
            return
        }

        lockedDeviceName = device.name
        selectedDeviceUID = device.uid
        isDeviceDisconnected = false

        if currentDeviceUID != device.uid {
            restoreDefaultInputDevice(to: device, sendNotification: false)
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
                restoreDefaultInputDevice(to: device, sendNotification: false)
                if !suppressNotifications {
                    sendNotificationMessage(
                        title: "设备已重新连接",
                        body: "锁定的音频输入设备「\(device.name)」已重新连接，已自动切换回该设备。"
                    )
                }
            } else if currentDeviceUID != lockedUID {
                restoreDefaultInputDevice(to: device, sendNotification: false)
            }
        } else {
            if !isDeviceDisconnected {
                isDeviceDisconnected = true
                if !suppressNotifications {
                    let deviceName = lockedDeviceName ?? "未知设备"
                    sendNotificationMessage(
                        title: "设备已断开连接",
                        body: "锁定的音频输入设备「\(deviceName)」已断开连接，设备重新连接后将自动切换回该设备。"
                    )
                }
            }
        }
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
