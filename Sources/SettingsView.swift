import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 12) {
                // Sezione Generali
                sectionCard(title: "General") {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Mode")
                                .font(.subheadline)
                            Spacer()
                            Picker("", selection: $settings.presentationMode) {
                                ForEach(AppPresentationMode.allCases) { m in
                                    Text(m.rawValue).tag(m)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        Divider().opacity(0.18).padding(.horizontal, 14)

                        HStack {
                            Text("Launch at login")
                                .font(.subheadline)
                            Spacer()
                            Toggle("", isOn: $settings.launchAtLogin)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        if let err = settings.loginItemError {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 8)
                        }

                        Divider().opacity(0.18).padding(.horizontal, 14)

                        HStack {
                            Text("Save to")
                                .font(.subheadline)
                            Spacer()
                            Picker("", selection: $settings.outputLocationMode) {
                                ForEach(OutputLocationMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        if settings.outputLocationMode == .customFolder {
                            Divider().opacity(0.18).padding(.horizontal, 14)
                            HStack {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                Text(settings.customFolderDisplayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Change…") {
                                    settings.chooseCustomOutputFolder()
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                        }

                        Divider().opacity(0.18).padding(.horizontal, 14)

                        HStack {
                            Text("Reveal in Finder when done")
                                .font(.subheadline)
                            Spacer()
                            Toggle("", isOn: $settings.revealInFinderWhenDone)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        Divider().opacity(0.18).padding(.horizontal, 14)

                        HStack {
                            Text("Play sound when done")
                                .font(.subheadline)
                            Spacer()
                            Toggle("", isOn: $settings.playSoundWhenDone)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }

                sectionCard(title: "Image Defaults") {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Default max size")
                                .font(.subheadline)
                            Spacer()
                            Toggle("", isOn: $settings.useDefaultImageTarget)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        if settings.useDefaultImageTarget {
                            Divider().opacity(0.18).padding(.horizontal, 14)
                            HStack(spacing: 10) {
                                Text("Limit")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                TextField("10", text: $settings.defaultImageTargetValue)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 68)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                Picker("", selection: $settings.defaultImageTargetUnit) {
                                    ForEach(SizeUnit.allCases) { u in
                                        Text(u.rawValue).tag(u)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                }

                sectionCard(title: "Audio Defaults") {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Format")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: $settings.defaultAudioFormat) {
                                ForEach(AudioOutputFormat.allCases) { f in
                                    Text(f.rawValue).tag(f)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        if !settings.defaultAudioFormat.isLossless {
                            Divider().opacity(0.18).padding(.horizontal, 14)

                            HStack {
                                Text("Mode")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: $settings.defaultAudioMode) {
                                    ForEach(AudioCompressionMode.allCases) { m in
                                        Text(m.rawValue).tag(m)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)

                            if settings.defaultAudioMode == .quality {
                                Divider().opacity(0.18).padding(.horizontal, 14)

                                HStack {
                                    Text("Quality")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Picker("", selection: $settings.defaultAudioPreset) {
                                        ForEach(AudioQualityPreset.allCases) { p in
                                            Text(p.rawValue).tag(p)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)
                                    .fixedSize()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                    }
                }

                sectionCard(title: "Video Defaults") {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Codec")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: $settings.defaultVideoCodec) {
                                ForEach(VideoCodecOption.allCases) { c in
                                    Text(c.rawValue).tag(c)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        Divider().opacity(0.18).padding(.horizontal, 14)

                        HStack {
                            Text("Mode")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: $settings.defaultVideoMode) {
                                ForEach(VideoCompressionMode.allCases) { m in
                                    Text(m.rawValue).tag(m)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        if settings.defaultVideoMode == .quality {
                            Divider().opacity(0.18).padding(.horizontal, 14)

                            HStack {
                                Text("Quality")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: $settings.defaultVideoPreset) {
                                    ForEach(VideoQualityPreset.allCases) { p in
                                        Text(p.rawValue).tag(p)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
            .padding(.bottom, 4)
        }
        .frame(maxHeight: 460)
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)

            content()
                .frame(maxWidth: .infinity)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
