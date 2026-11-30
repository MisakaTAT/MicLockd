import AppKit
import SwiftUI
import ServiceManagement
import Combine
import UserNotifications

enum LoginItemManager {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            print("Failed to \(enabled ? "register" : "unregister") login item: \(error)")
        }
        return isEnabled
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private weak var mainWindow: NSWindow?
    private var hasCenteredMainWindow = false
    var audioManager: AudioDeviceManager?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = self
        setupMenuBar()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func registerMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        window.styleMask.remove(.resizable)
        window.isMovableByWindowBackground = true
        window.delegate = self

        if !hasCenteredMainWindow {
            window.center()
            hasCenteredMainWindow = true
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.setActivationPolicy(.accessory)
        }

        return false
    }

    func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusMenu = menu
        item.menu = menu

        updateStatusBarIcon()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        if let audioManager = audioManager {
            let statusTitle: String
            if audioManager.isLocked {
                if audioManager.isDeviceDisconnected {
                    if let fallback = audioManager.activeFallbackDevice {
                        statusTitle = "设备断开 · 备用：\(fallback.name)"
                    } else {
                        statusTitle = "设备断开：\(audioManager.lockedDeviceName ?? "未知设备")"
                    }
                } else {
                    statusTitle = "已锁定：\(audioManager.lockedDeviceName ?? "未知设备")"
                }
            } else if audioManager.blockBluetoothInput {
                statusTitle = "防蓝牙保护中 · 当前：\(audioManager.currentDeviceName)"
            } else {
                statusTitle = "未锁定 · 当前：\(audioManager.currentDeviceName)"
            }
            let statusHeader = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
            statusHeader.isEnabled = false
            menu.addItem(statusHeader)
            menu.addItem(NSMenuItem.separator())
        }

        let deviceMenu = NSMenu()
        deviceMenu.autoenablesItems = false
        let deviceMenuItem = NSMenuItem(title: "选择设备", action: nil, keyEquivalent: "")
        deviceMenuItem.submenu = deviceMenu

        if let audioManager = audioManager {
            for device in audioManager.availableDevices {
                let isBlockedBT = !audioManager.isLocked && audioManager.blockBluetoothInput && device.transportType.isBluetooth
                let suffix = isBlockedBT ? "（蓝牙 · 已拦截）" : "（\(device.transportType.displayName)）"
                let item = NSMenuItem(title: "\(device.name)\(suffix)", action: #selector(selectDevice(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = device.uid
                item.state = (device.uid == audioManager.selectedDeviceUID) ? .on : .off
                item.isEnabled = !audioManager.isLocked && !isBlockedBT
                if let symbol = NSImage(systemSymbolName: device.transportType.symbolName, accessibilityDescription: device.transportType.displayName) {
                    symbol.isTemplate = true
                    item.image = symbol
                }
                deviceMenu.addItem(item)
            }

            if audioManager.availableDevices.isEmpty {
                let item = NSMenuItem(title: "无可用设备", action: nil, keyEquivalent: "")
                item.isEnabled = false
                deviceMenu.addItem(item)
            }

            deviceMenu.addItem(NSMenuItem.separator())
            let refreshItem = NSMenuItem(title: "刷新设备列表", action: #selector(refreshDevices), keyEquivalent: "")
            refreshItem.target = self
            refreshItem.isEnabled = !audioManager.isLocked
            deviceMenu.addItem(refreshItem)
        } else {
            let item = NSMenuItem(title: "加载中...", action: nil, keyEquivalent: "")
            item.isEnabled = false
            deviceMenu.addItem(item)
        }

        menu.addItem(deviceMenuItem)
        menu.addItem(NSMenuItem.separator())

        let isLocked = audioManager?.isLocked == true
        let lockTitle = isLocked ? "解锁设备" : "锁定设备"
        let lockMenuItem = NSMenuItem(title: lockTitle, action: #selector(toggleLock), keyEquivalent: "")
        lockMenuItem.target = self
        lockMenuItem.state = isLocked ? .on : .off
        lockMenuItem.isEnabled = isLocked || (audioManager?.availableDevices.isEmpty == false)
        menu.addItem(lockMenuItem)

        let blockBTItem = NSMenuItem(title: "防蓝牙抢麦", action: #selector(toggleBlockBluetooth), keyEquivalent: "")
        blockBTItem.target = self
        blockBTItem.state = (audioManager?.blockBluetoothInput == true) ? .on : .off
        blockBTItem.isEnabled = audioManager != nil
        menu.addItem(blockBTItem)

        menu.addItem(NSMenuItem.separator())

        let showWindowItem = NSMenuItem(title: "显示窗口", action: #selector(showWindow), keyEquivalent: "")
        showWindowItem.target = self
        menu.addItem(showWindowItem)

        let notifyItem = NSMenuItem(title: "通知提醒", action: #selector(toggleNotifications), keyEquivalent: "")
        notifyItem.target = self
        notifyItem.state = (audioManager?.notificationsEnabled ?? true) ? .on : .off
        notifyItem.isEnabled = audioManager != nil
        menu.addItem(notifyItem)

        let loginItem = NSMenuItem(title: "开机自启动", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = LoginItemManager.isEnabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private enum StatusBarIconState {
        case active
        case inactive
        case disconnected
    }

    func updateStatusBarIcon() {
        guard let button = statusItem?.button else { return }

        let state: StatusBarIconState
        let description: String

        if let audioManager = audioManager, audioManager.isLocked {
            if audioManager.isDeviceDisconnected {
                state = .disconnected
                description = "MicLockd - 锁定设备已断开"
            } else {
                state = .active
                description = "MicLockd - 已锁定"
            }
        } else if audioManager?.blockBluetoothInput == true {
            state = .active
            description = "MicLockd - 防蓝牙抢麦已开启"
        } else {
            state = .inactive
            description = "MicLockd - 未锁定"
        }

        button.image = makeMenuBarLogoImage(state: state, accessibilityDescription: description)
        button.toolTip = description
    }

    private func makeMenuBarLogoImage(state: StatusBarIconState, accessibilityDescription: String) -> NSImage {
        let canvasSize = NSSize(width: 18, height: 18)
        let image = NSImage(size: canvasSize, flipped: true) { rect in
            let unit: CGFloat = 15.0 / 380.0
            let pillWidth = 100.0 * unit
            let spacing = 42.0 * unit
            let totalWidth = pillWidth * 3.0 + spacing * 2.0
            let startX = (rect.width - totalWidth) / 2.0
            let centerY = rect.height / 2.0

            let leftHeight = 194.0 * unit
            let centerHeight = 380.0 * unit
            let rightHeight = 238.0 * unit

            let leftRect = NSRect(
                x: startX,
                y: centerY + 23.0 * unit - leftHeight / 2.0,
                width: pillWidth,
                height: leftHeight
            )
            let centerRect = NSRect(
                x: startX + pillWidth + spacing,
                y: centerY - centerHeight / 2.0,
                width: pillWidth,
                height: centerHeight
            )
            let rightRect = NSRect(
                x: startX + (pillWidth + spacing) * 2.0,
                y: centerY + 5.0 * unit - rightHeight / 2.0,
                width: pillWidth,
                height: rightHeight
            )

            let alpha: CGFloat = (state == .inactive) ? 0.42 : 1.0
            NSColor.black.withAlphaComponent(alpha).setFill()

            let radius = pillWidth / 2.0
            NSBezierPath(roundedRect: leftRect, xRadius: radius, yRadius: radius).fill()
            NSBezierPath(roundedRect: centerRect, xRadius: radius, yRadius: radius).fill()
            NSBezierPath(roundedRect: rightRect, xRadius: radius, yRadius: radius).fill()

            if state == .disconnected {
                let badgeDiameter: CGFloat = 4.2
                let badgeRect = NSRect(
                    x: rect.width - badgeDiameter - 0.5,
                    y: 0.8,
                    width: badgeDiameter,
                    height: badgeDiameter
                )
                let cutoutRect = badgeRect.insetBy(dx: -1.1, dy: -1.1)
                if let context = NSGraphicsContext.current?.cgContext {
                    context.saveGState()
                    context.setBlendMode(.clear)
                    NSBezierPath(ovalIn: cutoutRect).fill()
                    context.restoreGState()
                }
                NSColor.black.setFill()
                NSBezierPath(ovalIn: badgeRect).fill()
            }

            return true
        }

        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    private func resolvedMainWindow() -> NSWindow? {
        if let mainWindow {
            return mainWindow
        }
        return NSApp.windows.first { window in
            window.canBecomeMain && !(window is NSPanel)
        }
    }

    @objc func showWindow() {
        NSApp.setActivationPolicy(.regular)

        if let window = resolvedMainWindow() {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleLock() {
        guard let audioManager = audioManager else { return }
        if audioManager.isLocked {
            audioManager.stopLocking()
        } else {
            audioManager.startLocking()
        }
        updateStatusBarIcon()
    }

    @objc func toggleBlockBluetooth() {
        audioManager?.blockBluetoothInput.toggle()
        updateStatusBarIcon()
    }

    @objc func toggleNotifications() {
        audioManager?.notificationsEnabled.toggle()
    }

    @objc func toggleLoginItem() {
        if let audioManager {
            audioManager.setLaunchAtLogin(!LoginItemManager.isEnabled)
        } else {
            LoginItemManager.setEnabled(!LoginItemManager.isEnabled)
        }
    }

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    @objc func selectDevice(_ sender: NSMenuItem) {
        guard let deviceUID = sender.representedObject as? String else { return }
        audioManager?.selectDevice(uid: deviceUID)
    }

    @objc func refreshDevices() {
        audioManager?.refreshAvailableDevices()
    }

    func setAudioManager(_ manager: AudioDeviceManager) {
        if audioManager === manager {
            return
        }

        audioManager = manager
        cancellables.removeAll()

        manager.$isLocked
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusBarIcon()
            }
            .store(in: &cancellables)

        manager.$isDeviceDisconnected
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusBarIcon()
            }
            .store(in: &cancellables)

        manager.$blockBluetoothInput
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusBarIcon()
            }
            .store(in: &cancellables)

        updateStatusBarIcon()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
