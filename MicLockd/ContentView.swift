import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var audioManager: AudioDeviceManager

    var body: some View {
        VStack(spacing: 14) {
            header
            deviceCard
            preferencesCard
            primaryActionButton
        }
        .padding(.top, 28)
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .frame(width: 440)
        .fixedSize(horizontal: true, vertical: true)
        .background(backgroundView)
        .animation(.easeInOut(duration: 0.2), value: audioManager.isLocked)
        .animation(.easeInOut(duration: 0.2), value: audioManager.isDeviceDisconnected)
        .animation(.easeInOut(duration: 0.2), value: audioManager.blockBluetoothInput)
        .onAppear {
            audioManager.refreshLaunchAtLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            audioManager.refreshLaunchAtLoginStatus()
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AudioDeviceManager())
}

private extension ContentView {
    // MARK: - Semantic State

    var statusColor: Color {
        if audioManager.isLocked {
            return audioManager.isDeviceDisconnected ? .red : .green
        }
        if audioManager.blockBluetoothInput {
            return .blue
        }
        return .orange
    }

    var statusText: String {
        if audioManager.isLocked {
            return audioManager.isDeviceDisconnected ? "设备断开" : "已锁定"
        }
        if audioManager.blockBluetoothInput {
            return "防蓝牙中"
        }
        return "未锁定"
    }

    var subtitleText: String {
        if audioManager.isLocked {
            if audioManager.isDeviceDisconnected {
                if let fallback = audioManager.activeFallbackDevice {
                    return "备用守护中 · \(fallback.name)"
                }
                return "等待锁定的设备重新连接…"
            }
            return "自动守护默认音频输入设备"
        }
        if audioManager.blockBluetoothInput {
            return "拦截蓝牙切入 HFP，保持 A2DP 音质"
        }
        return "选择麦克风后点击下方按钮锁定"
    }

    var activeSelectedDevice: AudioDevice? {
        if let selected = audioManager.selectedDeviceUID,
           let match = audioManager.availableDevices.first(where: { $0.uid == selected }) {
            return match
        }
        return audioManager.availableDevices.first
    }

    var fallbackCandidateDevices: [AudioDevice] {
        let primaryUID = audioManager.isLocked ? audioManager.lockedDeviceUID : audioManager.selectedDeviceUID
        return audioManager.availableDevices.filter { $0.uid != primaryUID }
    }

    var disconnectedSavedFallbackUID: String? {
        guard let fallbackUID = audioManager.fallbackDeviceUID,
              !fallbackUID.isEmpty else {
            return nil
        }
        let primaryUID = audioManager.isLocked ? audioManager.lockedDeviceUID : audioManager.selectedDeviceUID
        guard fallbackUID != primaryUID,
              !fallbackCandidateDevices.contains(where: { $0.uid == fallbackUID }) else {
            return nil
        }
        return fallbackUID
    }

    var fallbackDisplayName: String {
        if let fallbackUID = audioManager.fallbackDeviceUID, !fallbackUID.isEmpty {
            if let device = fallbackCandidateDevices.first(where: { $0.uid == fallbackUID }) {
                return device.name
            }
            if fallbackUID == disconnectedSavedFallbackUID {
                return "\(audioManager.fallbackDeviceName ?? "已保存设备") (未连接)"
            }
        }
        return "未设置"
    }

    var displayedDeviceUID: String {
        if audioManager.isLocked, !audioManager.lockedDeviceUIDDisplay.isEmpty {
            return audioManager.lockedDeviceUIDDisplay
        }
        return activeSelectedDevice?.uid ?? ""
    }

    var isCurrentMatchingLock: Bool {
        audioManager.isLocked
            && !audioManager.isDeviceDisconnected
            && audioManager.currentDeviceUID == audioManager.lockedDeviceUID
    }

    // MARK: - Header

    var header: some View {
        HStack(spacing: 12) {
            appEmblem

            VStack(alignment: .leading, spacing: 2) {
                Text("MicLockd")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(subtitleText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            statusPill
        }
    }

    var appEmblem: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.black.opacity(0.08), lineWidth: 0.75)
                )
                .frame(width: 44, height: 44)
                .overlay {
                    MicLockdLogoMark()
                        .frame(width: 26, height: 26)
                }

            ZStack {
                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .frame(width: 18, height: 18)

                Image(
                    systemName: audioManager.isLocked
                        ? (audioManager.isDeviceDisconnected ? "exclamationmark.circle.fill" : "lock.circle.fill")
                        : (audioManager.blockBluetoothInput ? "checkmark.shield.fill" : "lock.open.fill")
                )
                .font(.system(size: (audioManager.isLocked || audioManager.blockBluetoothInput) ? 14 : 9, weight: .bold))
                .foregroundStyle(statusColor)
            }
            .offset(x: 4, y: 4)
        }
        .frame(width: 44, height: 44)
    }

    var statusPill: some View {
        HStack(spacing: 6) {
            ZStack {
                if (audioManager.isLocked && !audioManager.isDeviceDisconnected) || audioManager.blockBluetoothInput {
                    Circle()
                        .fill(statusColor.opacity(0.28))
                        .frame(width: 12, height: 12)
                }
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
            }

            Text(statusText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(statusColor)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(statusColor.opacity(0.12))
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(statusColor.opacity(0.25), lineWidth: 1)
        )
        .accessibilityLabel("锁定状态")
        .accessibilityValue(statusText)
    }

    // MARK: - Device Card

    var deviceCard: some View {
        VStack(spacing: 0) {
            primaryDeviceSection
                .padding(14)

            Divider()
                .padding(.horizontal, 14)

            fallbackDeviceRow
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

            Divider()
                .padding(.horizontal, 14)

            statusDetailsSection
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
        )
    }

    var primaryDeviceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Text("输入设备")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                if !audioManager.availableDevices.isEmpty {
                    Text("\(audioManager.availableDevices.count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }

                Spacer()

                Button(action: {
                    audioManager.refreshAvailableDevices()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("刷新")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(audioManager.isLocked ? .tertiary : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(audioManager.isLocked ? 0.02 : 0.05))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(audioManager.isLocked)
                .help("刷新音频输入设备列表")
            }

            if audioManager.isLocked && audioManager.isDeviceDisconnected {
                disconnectedBanner
            } else if audioManager.availableDevices.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "mic.slash")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    Text("未检测到可用的音频输入设备")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                deviceSelectorMenu
            }
        }
    }

    var deviceSelectorMenu: some View {
        Menu {
            ForEach(audioManager.availableDevices) { device in
                let isBlockedBT = !audioManager.isLocked && audioManager.blockBluetoothInput && device.transportType.isBluetooth
                Button {
                    audioManager.selectDevice(uid: device.uid)
                } label: {
                    let suffix = isBlockedBT ? "蓝牙 · 已拦截" : device.transportType.displayName
                    let labelText = "\(device.name) · \(suffix)"
                    if device.uid == activeSelectedDevice?.uid {
                        Label(labelText, systemImage: "checkmark")
                    } else {
                        Label(labelText, systemImage: device.transportType.symbolName)
                    }
                }
                .disabled(isBlockedBT)
            }
        } label: {
            let transport = activeSelectedDevice?.transportType ?? .unknown
            let iconTint: Color = audioManager.isLocked
                ? .green
                : (transport.isBluetooth ? .blue : .accentColor)

            HStack(spacing: 10) {
                Image(systemName: transport.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(iconTint)
                    .frame(width: 24, height: 24)
                    .background(iconTint.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(activeSelectedDevice?.name ?? "选择输入设备")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(audioManager.isLocked ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if activeSelectedDevice != nil {
                    Text(transport.displayName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(transport.isBluetooth ? .blue : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((transport.isBluetooth ? Color.blue : Color.primary).opacity(transport.isBluetooth ? 0.12 : 0.06))
                        .clipShape(Capsule())
                }

                Spacer(minLength: 4)

                if audioManager.isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .controlBackgroundColor).opacity(audioManager.isLocked ? 0.55 : 0.9))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.9), lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(audioManager.isLocked)
        .help(audioManager.isLocked ? "已锁定，解锁后可切换目标设备" : "点击选择默认音频输入设备")
    }

    var disconnectedBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)

                Text(audioManager.lockedDeviceName ?? "未知设备")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text("已断开")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.12))
                    .clipShape(Capsule())
            }

            Text(
                audioManager.activeFallbackDevice.map {
                    "已临时切换至备用设备「\($0.name)」，原设备重连后自动切回。"
                } ?? "原设备重新连接后，将自动恢复锁定并切换回该设备。"
            )
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.22), lineWidth: 1)
        )
    }

    var fallbackDeviceRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text("断连备用")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text("主设备拔出时防止蓝牙回退 HFP")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Menu {
                Button {
                    audioManager.selectFallbackDevice(uid: nil)
                } label: {
                    if audioManager.fallbackDeviceUID == nil {
                        Label("不自动兜底", systemImage: "checkmark")
                    } else {
                        Text("不自动兜底")
                    }
                }

                if let savedUID = disconnectedSavedFallbackUID {
                    Divider()
                    Button {
                        audioManager.selectFallbackDevice(uid: savedUID)
                    } label: {
                        Label("\(audioManager.fallbackDeviceName ?? "已保存设备") (未连接)", systemImage: "checkmark")
                    }
                }

                if !fallbackCandidateDevices.isEmpty {
                    Divider()
                    ForEach(fallbackCandidateDevices) { device in
                        Button {
                            audioManager.selectFallbackDevice(uid: device.uid)
                        } label: {
                            let labelText = "\(device.name) · \(device.transportType.displayName)"
                            if device.uid == audioManager.fallbackDeviceUID {
                                Label(labelText, systemImage: "checkmark")
                            } else {
                                Label(labelText, systemImage: device.transportType.symbolName)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(fallbackDisplayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(audioManager.fallbackDeviceUID == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 155, alignment: .trailing)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(fallbackCandidateDevices.isEmpty && disconnectedSavedFallbackUID == nil)
            .help("锁定设备断开时临时切换到的备用麦克风")
        }
    }

    var statusDetailsSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("当前系统默认")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    if isCurrentMatchingLock {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    }
                    Text(audioManager.currentDeviceName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(audioManager.currentDeviceName)
                }
            }
            .frame(height: 18)

            HStack(spacing: 8) {
                Text("设备 UID")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Text(displayedDeviceUID.isEmpty ? "—" : displayedDeviceUID)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(displayedDeviceUID.isEmpty ? "无可用设备" : displayedDeviceUID)

                Button(action: {
                    audioManager.copyDeviceUID(displayedDeviceUID)
                }) {
                    Image(systemName: audioManager.didCopyLockedUID ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(audioManager.didCopyLockedUID ? .green : .secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .disabled(displayedDeviceUID.isEmpty)
                .opacity(displayedDeviceUID.isEmpty ? 0.35 : 1)
                .help(audioManager.didCopyLockedUID ? "已复制" : "复制设备 UID")
            }
            .frame(height: 18)
        }
    }

    // MARK: - Preferences Card

    var preferencesCard: some View {
        VStack(spacing: 0) {
            preferenceRow(
                icon: "headphones",
                iconColor: audioManager.blockBluetoothInput ? .blue : .secondary,
                title: "防蓝牙抢麦",
                subtitle: "拦截蓝牙耳机切入 HFP，保持 A2DP 高音质",
                isOn: $audioManager.blockBluetoothInput
            )

            Divider()
                .padding(.horizontal, 14)

            preferenceRow(
                icon: "bell.badge",
                title: "通知提醒",
                subtitle: "自动恢复、拦截蓝牙或断连时推送通知",
                isOn: $audioManager.notificationsEnabled
            )

            Divider()
                .padding(.horizontal, 14)

            preferenceRow(
                icon: "power",
                title: "开机自启动",
                subtitle: "登录 macOS 后在菜单栏自动运行",
                isOn: Binding(
                    get: { audioManager.launchAtLogin },
                    set: { audioManager.setLaunchAtLogin($0) }
                )
            )
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
        )
    }

    func preferenceRow(
        icon: String,
        iconColor: Color = .secondary,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(iconColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Primary Action Button

    var primaryActionButton: some View {
        Button(action: {
            if audioManager.isLocked {
                audioManager.stopLocking()
            } else {
                audioManager.startLocking()
            }
        }) {
            HStack(spacing: 7) {
                Image(systemName: audioManager.isLocked ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(audioManager.isLocked ? "解除锁定" : "锁定当前设备")
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(audioManager.isLocked ? .orange : .green)
        .disabled(!audioManager.isLocked && audioManager.availableDevices.isEmpty)
    }

    // MARK: - Surfaces

    var cardBackground: some View {
        Color(nsColor: .controlBackgroundColor).opacity(0.65)
            .background(.ultraThinMaterial)
    }

    var backgroundView: some View {
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor)

            RadialGradient(
                colors: [
                    statusColor.opacity(0.14),
                    statusColor.opacity(0.04),
                    Color.clear
                ],
                center: .topLeading,
                startRadius: 10,
                endRadius: 340
            )
        }
        .ignoresSafeArea()
    }
}

private struct MicLockdLogoMark: View {
    private static let brandBlue = Color(.sRGB, red: 25.0 / 255.0, green: 96.0 / 255.0, blue: 253.0 / 255.0, opacity: 1.0)
    private static let brandGreen = Color(.sRGB, red: 11.0 / 255.0, green: 196.0 / 255.0, blue: 138.0 / 255.0, opacity: 1.0)

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let unit = side / 384.0
            let pillWidth = 100.0 * unit
            let spacing = 42.0 * unit

            HStack(spacing: spacing) {
                Capsule()
                    .fill(Self.brandBlue)
                    .frame(width: pillWidth, height: 194.0 * unit)
                    .offset(y: 23.0 * unit)

                Capsule()
                    .fill(Self.brandGreen)
                    .frame(width: pillWidth, height: 380.0 * unit)

                Capsule()
                    .fill(Self.brandBlue)
                    .frame(width: pillWidth, height: 238.0 * unit)
                    .offset(y: 5.0 * unit)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
