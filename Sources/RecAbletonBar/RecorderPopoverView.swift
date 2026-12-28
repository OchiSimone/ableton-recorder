import SwiftUI
import RecAbletonCore

struct RecorderPopoverView: View {
    @ObservedObject var vm: RecorderViewModel

    private let barPresets = [4, 8, 16, 32]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            timingSection
            primaryActionButton
            Divider()
            captureAndBackgroundSection
            Divider()
            footerSection
        }
        .padding(14)
        .frame(width: 316)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("ableton recorder")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)

            Spacer()

            Text(phasePillText)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(vm.phase == .recording ? Color.white : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(vm.phase == .recording ? Color.red.opacity(0.85) : Color.primary.opacity(0.08))
                )
        }
    }

    private var phasePillText: String {
        switch vm.phase {
        case .idle:
            return "ready"
        case .starting:
            return "starting"
        case .recording:
            if let target = vm.formattedTarget {
                return "\(vm.formattedElapsed) / \(target)"
            }
            return vm.formattedElapsed
        case .exporting:
            return "exporting mp4"
        case .failed:
            return "error"
        }
    }

    private var timingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("musical timing")
                Spacer()
                HStack(spacing: 4) {
                    glassToggle("auto", selected: vm.autoStopEnabled, compact: true) {
                        vm.autoStopEnabled = true
                    }
                    glassToggle("free", selected: !vm.autoStopEnabled, compact: true) {
                        vm.autoStopEnabled = false
                    }
                }
                .disabled(vm.isLockedForEditing)
            }

            VStack(alignment: .leading, spacing: 8) {
                // ableton link status row
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.linkConnected ? Color.green : Color.orange.opacity(0.8))
                        .frame(width: 7, height: 7)
                    Text(vm.linkConnected ? "link: connected" : "link: off")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(vm.linkConnected ? Color.primary : Color.secondary)
                    Spacer()
                    glassToggle("setup guide", selected: false, compact: true) {
                        vm.openSetupGuide()
                    }
                }

                // bpm
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        fieldLabel("bpm")
                        if vm.linkConnected {
                            Text("live")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.green)
                        }
                    }
                    Spacer()
                    stepButton("-") { vm.stepBPM(by: -1) }
                    TextField("140", text: $vm.bpmInput, onCommit: { vm.commitBPMInput() })
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .frame(width: 64)
                        .onChange(of: vm.bpmInput) { _, _ in
                            let clean = vm.bpmInput.replacingOccurrences(of: ",", with: ".")
                            if let val = Double(clean), val >= MusicalTiming.minBPM, val <= MusicalTiming.maxBPM {
                                vm.bpm = val
                            }
                        }
                    stepButton("+") { vm.stepBPM(by: 1) }
                }

                // bars
                HStack(spacing: 5) {
                    fieldLabel("bars")
                    Spacer()
                    ForEach(barPresets, id: \.self) { count in
                        glassToggle("\(count)", selected: vm.bars == count, compact: true) {
                            vm.selectBars(count)
                        }
                    }
                    TextField("8", text: $vm.barsInput, onCommit: { vm.commitBarsInput() })
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .frame(width: 42)
                        .onChange(of: vm.barsInput) { _, _ in
                            if let val = Int(vm.barsInput.trimmingCharacters(in: .whitespaces)),
                               val >= MusicalTiming.minBars, val <= MusicalTiming.maxBars {
                                vm.bars = val
                            }
                        }
                }

                // time signature (2 editable numeric inputs)
                HStack(spacing: 6) {
                    fieldLabel("time sig")
                    Spacer()
                    TextField("4", text: $vm.sigNumeratorInput, onCommit: { vm.commitSignatureInputs() })
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .frame(width: 44)
                        .onChange(of: vm.sigNumeratorInput) { _, _ in
                            if let num = Int(vm.sigNumeratorInput.trimmingCharacters(in: .whitespaces)),
                               num >= 1, num <= 64 {
                                vm.signature = TimeSignature(numerator: num, denominator: vm.signature.denominator)
                            }
                        }

                    Text("/")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)

                    TextField("4", text: $vm.sigDenominatorInput, onCommit: { vm.commitSignatureInputs() })
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .frame(width: 44)
                        .onChange(of: vm.sigDenominatorInput) { _, _ in
                            if let den = Int(vm.sigDenominatorInput.trimmingCharacters(in: .whitespaces)),
                               den >= 1, den <= 64 {
                                vm.signature = TimeSignature(numerator: vm.signature.numerator, denominator: den)
                            }
                        }
                }

                // duration readout
                Text(durationReadoutText)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .padding(10)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(vm.autoStopEnabled ? 1.0 : 0.5)
            .disabled(vm.isLockedForEditing || !vm.autoStopEnabled)
        }
    }

    private var durationReadoutText: String {
        if !vm.autoStopEnabled {
            return "duration: free (stop manually)"
        }
        if let secs = vm.calculatedDuration {
            return "exact duration: \(MusicalTiming.formatDuration(secs))"
        }
        return "duration: check bpm/bars"
    }

    private var primaryActionButton: some View {
        VStack(spacing: 6) {
            Button(action: { vm.toggleRecording() }) {
                HStack(spacing: 8) {
                    Image(systemName: vm.phase == .recording ? "stop.fill" : "record.circle")
                        .font(.system(size: 12, weight: .semibold))
                    Text(primaryButtonTitle)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(vm.phase == .recording ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(vm.phase == .recording ? Color.red.opacity(0.85) : Color.accentColor.opacity(0.22))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(vm.phase == .recording ? Color.red : Color.accentColor.opacity(0.55), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isBusy)

            if vm.phase == .recording && vm.activeTargetDuration != nil {
                ProgressView(value: vm.progressFraction)
                    .progressViewStyle(.linear)
                    .tint(.red)
            }

            if vm.autoStopEnabled && vm.linkConnected && vm.linkIsPlaying && vm.phase == .idle {
                Text("pause ableton first to record on beat 1")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !vm.statusMessage.isEmpty && vm.statusMessage != "ready" {
                Text(vm.statusMessage)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var primaryButtonTitle: String {
        switch vm.phase {
        case .idle, .failed:
            return vm.autoStopEnabled ? "record loop (\(vm.bars) bars)" : "record loop"
        case .starting:
            return "starting..."
        case .recording:
            return "stop recording"
        case .exporting:
            return "exporting 9:16 mp4..."
        }
    }

    private var captureAndBackgroundSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("capture & 9:16 frame")

            HStack(spacing: 6) {
                glassToggle("ableton only", selected: vm.selectedSource == .ableton) {
                    vm.selectedSource = .ableton
                }
                glassToggle("full screen", selected: vm.selectedSource == .screen) {
                    vm.selectedSource = .screen
                }
            }
            .disabled(vm.isLockedForEditing)

            VStack(spacing: 5) {
                glassToggle("fit all ableton screen", selected: vm.selectedFrame == .fit) {
                    vm.selectedFrame = .fit
                }
                glassToggle("full ableton in 9:16 (cropped)", selected: vm.selectedFrame == .crop) {
                    vm.selectedFrame = .crop
                }
            }
            .disabled(vm.isLockedForEditing)

            VStack(alignment: .leading, spacing: 5) {
                Text("background: \(vm.backgroundDisplayName)")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    glassToggle("choose image", selected: false) {
                        vm.chooseBackgroundImage()
                    }
                    glassToggle("clear", selected: vm.selectedBackgroundPath == nil) {
                        vm.clearBackgroundImage()
                    }
                }
            }
            .disabled(vm.isLockedForEditing)
        }
    }

    private var footerSection: some View {
        HStack(spacing: 6) {
            glassToggle("last video", selected: false) {
                vm.revealLastVideo()
            }
            .disabled(vm.lastOutputURL == nil)
            .opacity(vm.lastOutputURL == nil ? 0.45 : 1.0)

            glassToggle("folder", selected: false) {
                vm.openVideosFolder()
            }

            glassToggle("quit", selected: false) {
                vm.quitApp()
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .regular, design: .default))
            .foregroundStyle(.secondary)
    }

    private func stepButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    private func glassToggle(
        _ title: String,
        selected: Bool,
        compact: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 10 : 11, weight: selected ? .semibold : .regular, design: .rounded))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(maxWidth: compact ? nil : .infinity)
                .padding(.horizontal, compact ? 7 : 8)
                .frame(height: compact ? 24 : 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }
}
