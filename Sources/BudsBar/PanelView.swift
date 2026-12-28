import SwiftUI

// MARK: - Panel

struct PanelView: View {
    @Bindable var buds: BudsManager

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showingHelp         = false
    @State private var showingRenameSheet  = false
    @State private var showingAboutSheet   = false
    @State private var newDeviceName       = ""

    @AppStorage("hide_when_unavailable") private var hideWhenUnavailable = false
    @AppStorage("info_card_open") private var infoOpen = false

    var body: some View {
        VStack(spacing: 0) {
            headerRow
            separator
            ScrollView(.vertical) {
                VStack(spacing: 12) {
                    if buds.useMockDevice {
                        Label("Simulation · sample data", systemImage: "testtube.2")
                            .font(.caption)
                            .foregroundStyle(.purple)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let err = buds.lastError {
                        errorBanner(err)
                    }
                    if buds.isConnected {
                        batterySection.panelCard()
                        VStack(spacing: 0) {
                            noisePicker
                            if buds.mode == .noiseCancellation {
                                separator
                                ancSection
                            }
                        }.panelCard()
                        infoSection.panelCard()
                    } else {
                        notConnectedBanner.panelCard()
                    }
                }
                .padding(14)
            }
            .frame(maxHeight: buds.isConnected ? 520 : 180)
            separator
            footerRow
        }
        .background(.regularMaterial)
        .frame(width: 380)
        .onAppear { buds.refreshConnectionState(); buds.queryBattery() }
        .sheet(isPresented: $showingRenameSheet) { renameSheet }
        .sheet(isPresented: $showingAboutSheet)  { aboutSheet  }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: buds.isConnected)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: buds.mode)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: buds.ancLevel)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: infoOpen)
    }

    // MARK: – Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            // Device icon
            Image(systemName: "airpods.pro")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 36)
                .accessibilityHidden(true)

            // Name + status
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(buds.isPaired ? buds.name : "Your earbuds")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .help(buds.name)

                }

                HStack(spacing: 4) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 5, height: 5)
                    Text(statusLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                }
            }

            Spacer()

            if buds.isBusy {
                ProgressView().controlSize(.small)
            }

            if buds.isPaired {
                Button(buds.isConnected ? "Disconnect" : "Connect") {
                    buds.isConnected ? buds.disconnect() : buds.connect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(buds.isBusy)
            }

            // ··· menu
            Menu {
                Button { newDeviceName = buds.name; showingRenameSheet = true }
                    label: { Label("Rename in This App…", systemImage: "pencil") }
                    .disabled(!buds.isPaired)
                Menu("Switch Device") {
                    ForEach(buds.availableDevices) { device in
                        Button { buds.selectDevice(address: device.address) } label: {
                            Label(device.name, systemImage: device.address == buds.deviceInfo.bluetoothAddress ? "checkmark" : "earbuds")
                        }
                    }
                    Divider()
                    Button("Refresh Paired Devices") { buds.scanForDevices() }
                }
                .disabled(buds.isBusy)
                Button("Bluetooth Settings…", action: openBluetoothSettings)
                Button { showingAboutSheet = true }
                    label: { Label("About", systemImage: "info.circle") }
                Divider()
                Button { buds.useMockDevice.toggle() } label: {
                    Label(
                        buds.useMockDevice ? "Use Live Hardware" : "Use Simulation",
                        systemImage: buds.useMockDevice ? "antenna.radiowaves.left.and.right" : "macbook.and.iphone"
                    )
                }
                Divider()
                Toggle("Hide When Unavailable", isOn: $hideWhenUnavailable)
                Button("Quit BudsBar") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.secondary)
            }
            .accessibilityLabel("Device options")
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var statusLabel: String {
        guard buds.isPaired else { return "Not paired" }
        if buds.isBusy { return buds.isConnected ? "Disconnecting…" : "Connecting…" }
        if buds.isConnected {
            if buds.isControlChannelOpen { return "Connected" }
            return buds.lastError == nil ? "Connecting controls…" : "Connected · controls unavailable"
        }
        return "Disconnected"
    }
    private var statusColor: Color {
        guard buds.isPaired else { return .secondary }
        return buds.isControlChannelOpen && !buds.isBusy ? .green : .orange
    }

    private var footerRow: some View {
        HStack {
            Button(action: openBluetoothSettings) {
                Label("Bluetooth Settings", systemImage: "gearshape")
            }
            Spacer()
            if !buds.isConnected {
                Button("Refresh") { buds.scanForDevices() }
                    .disabled(buds.isBusy)
            }
        }
        .font(.callout)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: – Not connected

    private var notConnectedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: buds.isPaired ? "earbuds" : "info.circle")
                .font(.system(size: 15))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            Text(buds.isPaired
                 ? "Take earbuds out of the case, then tap Connect."
                 : "Pair your realme, OPPO, or OnePlus earbuds in Bluetooth Settings, then refresh paired devices.")
                .font(.system(size: 12))
                .foregroundStyle(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private func errorBanner(_ msg: String) -> some View {
        Label(msg, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: – Battery

    private var batterySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader("Battery")
                Spacer()
                Button { buds.queryBattery() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .help("Refresh battery readings")
                    .accessibilityLabel("Refresh battery readings")
                    .disabled(!buds.isControlChannelOpen || buds.isBusy)
            }

            HStack(spacing: 8) {
                batteryCell("Left",  icon: "earbud.left",
                            pct: buds.battery.left,    charging: buds.battery.isLeftCharging,
                            placement: buds.placement.left)
                batteryCell("Right", icon: "earbud.right",
                            pct: buds.battery.right,   charging: buds.battery.isRightCharging,
                            placement: buds.placement.right)
                batteryCell("Case",  icon: "airpods.pro.chargingcase.wireless.fill",
                            pct: buds.battery.enclosure, charging: buds.battery.isEnclosureCharging)
            }
            if buds.battery.left == nil || buds.battery.right == nil || buds.battery.enclosure == nil {
                Text("A dash means no reading. Open the case to wake it.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func batteryCell(
        _ name: String, icon: String,
        pct: Int?, charging: Bool = false,
        placement: BudsPlacement? = nil
    ) -> some View {
        let inCase = placement == .inCase

        return VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(height: 26)
                .accessibilityHidden(true)
            Text(name).font(.callout)
            HStack(spacing: 3) {
                Text(pct.map { "\($0)%" } ?? "—")
                    .font(.headline)
                    .monospacedDigit()
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
            .foregroundStyle(pct.map { $0 < 20 && !charging ? Color.red : Color.primary } ?? .secondary)
            Text(charging ? "Charging" : (inCase ? "In case" : (placement == .inUse ? "In use" : "")))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(height: 14)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue((pct.map { "\($0) percent" } ?? "Battery unknown")
            + (charging ? ", charging" : "")
            + (inCase ? ", in case" : (placement == .inUse ? ", in use" : "")))
    }

    // MARK: – Noise picker

    private var noisePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader("Noise Control")
                Spacer()
                if buds.isChangingNoiseMode || !buds.isControlChannelOpen {
                    Label(buds.isChangingNoiseMode ? "Confirming…" : "Connecting…", systemImage: "clock")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.secondary)
                }
                Button { showingHelp.toggle() } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About noise control")
                .popover(isPresented: $showingHelp, arrowEdge: .bottom) { helpPopover }
            }

            HStack(spacing: 6) {
                if let mode = buds.mode {
                    Text("Current: \(mode.label)\(mode == .noiseCancellation ? buds.ancLevel.map { " · \($0.label)" } ?? "" : "")")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary)
                } else {
                    Text(buds.isControlChannelOpen ? "Current mode: waiting for earbuds…" : "Current mode: unavailable")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                Button { buds.queryNoiseMode() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Refresh current noise mode")
                .accessibilityLabel("Refresh current noise mode")
                .disabled(!buds.isControlChannelOpen || buds.isBusy || buds.isChangingNoiseMode)
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.secondary)

            Picker("Noise control", selection: Binding<NoiseMode?>(
                get: { buds.mode },
                set: { if let mode = $0 { buds.set(mode: mode) } }
            )) {
                if buds.mode == nil { Text("Unknown").tag(nil as NoiseMode?) }
                ForEach(NoiseMode.allCases) { mode in
                    Text(mode.label).tag(Optional(mode))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!buds.isControlChannelOpen || buds.isBusy || buds.isChangingNoiseMode)
        }
        .padding(16)
    }

    private var helpPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Noise Control").font(.system(size: 13, weight: .semibold))
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Label("ANC — blocks outside sound", systemImage: "waveform.slash")
                Label("Transparency — lets sound in", systemImage: "ear.and.waveform")
                Label("Off — saves battery",         systemImage: "ear")
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.secondary)
        }
        .padding(14)
        .frame(width: 220)
    }

    // MARK: – ANC level

    private var ancSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("ANC Level")

            Picker("ANC strength", selection: Binding<ANCLevel?>(
                get: { buds.ancLevel },
                set: { if let level = $0 { buds.set(ancLevel: level) } }
            )) {
                if buds.ancLevel == nil { Text("Unknown").tag(nil as ANCLevel?) }
                ForEach(ANCLevel.allCases) { level in
                    Text(level.label).tag(Optional(level))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!buds.isControlChannelOpen || buds.isBusy || buds.isChangingNoiseMode)

            if let detail = buds.ancLevel?.detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: – Device info

    private var infoSection: some View {
        DisclosureGroup("Device Details", isExpanded: $infoOpen) {
            VStack(spacing: 4) {
                infoRow("Model", buds.deviceInfo.modelName)
                infoRow("Controls", buds.isControlChannelOpen ? "Connected" : "Unavailable")
                if !buds.useMockDevice {
                    infoRow("Bluetooth address", buds.deviceInfo.bluetoothAddress)
                }
            }
            .padding(.top, 8)
        }
        .font(.callout)
        .padding(16)
    }

    private func infoRow(_ key: String, _ val: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
            Spacer()
            Text(val)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 4)
    }

    // MARK: – Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }

    private var separator: some View {
        Divider()
    }

    // MARK: – Sheets

    private var renameSheet: some View {
        VStack(spacing: 16) {
            Text("Rename in This App").font(.headline)
            Text("This name is saved on this Mac only.").font(.caption).foregroundStyle(.secondary)
            TextField("Name", text: $newDeviceName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
            HStack(spacing: 10) {
                Button("Cancel") { showingRenameSheet = false }.keyboardShortcut(.cancelAction)
                Button("Save") { buds.rename(to: newDeviceName); showingRenameSheet = false }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 280)
    }

    private var aboutSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "airpods.pro")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Realme TWS Mac Controller").font(.headline)
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                infoRow("Device",   buds.name)
                infoRow("Status",   buds.isConnected ? "Connected" : "Disconnected")
                infoRow("Channel",  buds.isControlChannelOpen ? "Active" : "Closed")
                infoRow("Backend",  buds.useMockDevice ? "Mock" : "Live Bluetooth")
            }
            HStack { Spacer(); Button("Done") { showingAboutSheet = false }.keyboardShortcut(.defaultAction) }
        }
        .padding(22)
        .frame(width: 300)
    }
}

private extension View {
    func panelCard() -> some View {
        self
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}
