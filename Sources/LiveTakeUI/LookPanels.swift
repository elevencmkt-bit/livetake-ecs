import LiveTakeCore
import LiveTakeMedia
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Color tab (per clip: conversion switch, LUT filters, light and colour)

struct ColorTab: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let i = model.selectedIndex {
                let clipID = model.montage.shots[i].clipID
                let c = model.clipLook(clipID)
                VStack(alignment: .leading, spacing: 3) {
                    SectionTitle(text: "Colour · \(clipID)")
                    Text("Applies to every shot of this clip.").font(.system(size: 11)).foregroundStyle(Theme.muted)
                }

                if model.look.logProfile != .none {
                    ToggleRow(title: model.look.logProfile.label, subtitle: "Conversion on this clip (before the colour and the LUT)",
                              isOn: c.convert) { on in model.updateClipLook(clipID) { $0.convert = on } }
                } else if let s = model.logSuggestion {
                    SuggestionCard(model: model, profile: s)
                }
                CameraProfileNote(model: model, clipID: clipID)

                HStack {
                    SectionTitle(text: "Filters (LUT)")
                    Spacer()
                    Button { model.importLUTs(openPanel(types: [UTType(filenameExtension: "cube") ?? .data], multiple: true)) } label: {
                        Label("Import", systemImage: "plus").lineLimit(1)
                    }
                    .buttonStyle(PillButtonStyle(kind: .ghost))
                }
                // Names only: the colour is judged on the large preview, which follows every change.
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    LUTTile(model: model, clipID: clipID, lutID: nil, title: "None", selected: c.lutID == nil)
                    ForEach(model.lutEntries) { e in
                        LUTTile(model: model, clipID: clipID, lutID: e.id, title: e.title, selected: c.lutID == e.id)
                    }
                }
                if model.lutEntries.isEmpty {
                    Text("Import a .cube LUT (or drop it on the window). It stays in LiveTake for every project.")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                if c.lutID != nil {
                    ValueSlider(title: "Intensity", value: c.lutAmount, range: 0...1, defaultValue: 1,
                                format: { "\(Int(($0 * 100).rounded()))%" }) { v in
                        model.updateClipLook(clipID) { $0.lutAmount = v }
                    }
                }

                SectionTitle(text: "Light and colour")
                ValueSlider(title: "Exposure", value: c.exposure, range: -2...2, defaultValue: 0,
                            format: { String(format: "%+.1f", $0) }) { v in model.updateClipLook(clipID) { $0.exposure = v } }
                ValueSlider(title: "Contrast", value: c.contrast, range: -1...1, defaultValue: 0,
                            format: pct) { v in model.updateClipLook(clipID) { $0.contrast = v } }
                ValueSlider(title: "Highlights", value: c.highlights, range: -1...1, defaultValue: 0,
                            format: pct) { v in model.updateClipLook(clipID) { $0.highlights = v } }
                ValueSlider(title: "Shadows", value: c.shadows, range: -1...1, defaultValue: 0,
                            format: pct) { v in model.updateClipLook(clipID) { $0.shadows = v } }
                ValueSlider(title: "Saturation", value: c.saturation, range: -1...1, defaultValue: 0,
                            format: pct) { v in model.updateClipLook(clipID) { $0.saturation = v } }
                ValueSlider(title: "Temperature", value: c.temperature, range: -1...1, defaultValue: 0,
                            format: pct) { v in model.updateClipLook(clipID) { $0.temperature = v } }
                ValueSlider(title: "Tint", value: c.tint, range: -1...1, defaultValue: 0,
                            format: pct) { v in model.updateClipLook(clipID) { $0.tint = v } }
                Text("Double-click a name to reset it.").font(.system(size: 10.5)).foregroundStyle(Theme.muted)

                HStack(spacing: 6) {
                    Button { model.resetClipLook(clipID) } label: { Text("Reset").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle())
                        .disabled(c.isNeutral)
                    Button { model.copyLookToAllClips(from: clipID) } label: { Text("Copy to all clips").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle())
                        .disabled(model.clips.count < 2)
                }
                Button { model.compare.toggle() } label: {
                    Label(model.compare ? "Hide before / after" : "Before / after, side by side", systemImage: "rectangle.split.2x1")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(kind: model.compare ? .primary : .secondary))
            } else {
                SectionTitle(text: "Colour")
                Text("Click a shot on the timeline to adjust the light, colour and LUT of its clip.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
        }
    }

    func pct(_ v: Double) -> String { String(format: "%+d", Int((v * 100).rounded())) }
}

/// A LUT as a simple chip with its name (no thumbnail).
struct LUTTile: View {
    @ObservedObject var model: EditorModel
    let clipID: String
    let lutID: String?
    let title: String
    let selected: Bool

    var body: some View {
        Button {
            model.updateClipLook(clipID) { $0.lutID = lutID; if lutID != nil { $0.lutAmount = 1 } }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: lutID == nil ? "circle.slash" : "camera.filters")
                    .font(.system(size: 10.5))
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Theme.yellow : Theme.soft)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.yellow.opacity(0.1) : Theme.panel2))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? Theme.yellow : Theme.line, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// What the camera wrote about this clip, so a wrong conversion is easy to spot.
struct CameraProfileNote: View {
    @ObservedObject var model: EditorModel
    let clipID: String

    var body: some View {
        let hint: LogProfile? = model.clip(clipID)?.logHint
        let project: LogProfile = model.look.logProfile
        VStack(alignment: .leading, spacing: 6) {
            Text(text(hint)).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            if let hint, project != .none, project != hint {
                HStack(spacing: 6) {
                    Text("The project is on \(project.shortLabel).").font(.system(size: 11)).foregroundStyle(Theme.yellow)
                    Spacer(minLength: 0)
                    Button("Use \(hint.shortLabel)") { model.setLogProfile(hint) }.buttonStyle(PillButtonStyle(kind: .ghost))
                }
            }
        }
    }

    func text(_ hint: LogProfile?) -> String {
        guard let hint else { return "Camera file: no S-Log in its metadata." }
        return "Camera file: recorded in \(hint.shortLabel)."
    }
}

struct SuggestionCard: View {
    @ObservedObject var model: EditorModel
    let profile: LogProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("These clips were shot in \(profile.shortLabel)", systemImage: "camera.aperture")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.yellow)
            Text("Turn on the conversion to see them with normal colour (Rec.709).")
                .font(.system(size: 11)).foregroundStyle(Theme.soft)
            HStack(spacing: 6) {
                Button("Turn on \(profile.label)") { model.setLogProfile(profile) }.buttonStyle(PillButtonStyle(kind: .primary))
                Button("Not now") { model.dismissLogSuggestion() }.buttonStyle(PillButtonStyle(kind: .ghost))
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.yellow.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.yellow.opacity(0.4)))
    }
}

// MARK: - Video tab (whole project: conversion, effects, text, output)

struct VideoTab: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Colour conversion")
                Text("For clips shot in S-Log. Runs first, before the colour and the LUT.")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                Segmented(options: LogProfile.allCases.map { ($0, $0.shortLabel) }, selected: model.look.logProfile) {
                    model.setLogProfile($0)
                }
                if model.look.logProfile != .none {
                    Text("\(model.look.logProfile.label) on all clips. Switch it off for one clip in Color.")
                        .font(.system(size: 11)).foregroundStyle(Theme.soft)
                } else if let s = model.logSuggestion {
                    SuggestionCard(model: model, profile: s)
                }
            }

            Divider().overlay(Theme.line)
            SectionTitle(text: "Effects")
            ToggleRow(title: "Fade in", subtitle: "From black at the start (music too)", isOn: model.look.fadeIn) { model.look.fadeIn = $0 }
            ToggleRow(title: "Fade out", subtitle: "To black at the end, with the music", isOn: model.look.fadeOut) { model.look.fadeOut = $0 }
            let shots = model.montage.shots
            let flashes = shots.filter(\.flash).count
            let zooms = shots.filter(\.zoom).count
            VStack(alignment: .leading, spacing: 6) {
                Text("Flash on the cuts · \(flashes) of \(shots.count)").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 6) {
                    Button { model.setFlash(nil, true) } label: { Text("All cuts").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle()).disabled(shots.isEmpty || flashes == shots.count)
                    Button { model.setFlash(nil, false) } label: { Text("None").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle()).disabled(flashes == 0)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Dynamic zoom · \(zooms) of \(shots.count) shots").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 6) {
                    Button { model.setZoom(nil, true) } label: { Text("All shots").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle()).disabled(shots.isEmpty || zooms == shots.count)
                    Button { model.setZoom(nil, false) } label: { Text("None").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle()).disabled(zooms == 0)
                }
                ValueSlider(title: "Zoom strength", value: model.look.zoomAmount, range: 0.03...0.15, defaultValue: 0.08,
                            format: { "\(Int(($0 * 100).rounded()))%" }) { model.look.zoomAmount = $0 }
            }
            Text("Per shot: Edit › Effects.").font(.system(size: 10.5)).foregroundStyle(Theme.muted)

            Divider().overlay(Theme.line)
            VStack(alignment: .leading, spacing: 3) {
                SectionTitle(text: "Text")
                Text("Off by default: the video comes out clean.").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            ToggleRow(title: "Title at the start", subtitle: "First 2 seconds", isOn: model.look.title.enabled) { model.look.title.enabled = $0 }
            if model.look.title.enabled {
                ThemedField(placeholder: "Title", text: Binding(get: { model.look.title.line1 }, set: { model.look.title.line1 = $0 }))
                ThemedField(placeholder: "Second line (optional)", text: Binding(get: { model.look.title.line2 }, set: { model.look.title.line2 = $0 }))
            }
            ToggleRow(title: "End card", subtitle: "Last 2 seconds, over the dimmed video", isOn: model.look.endCard.enabled) { model.look.endCard.enabled = $0 }
            if model.look.endCard.enabled {
                ThemedField(placeholder: "Client or event", text: Binding(get: { model.look.endCard.line1 }, set: { model.look.endCard.line1 = $0 }))
                ThemedField(placeholder: "Website or @handle (optional)", text: Binding(get: { model.look.endCard.line2 }, set: { model.look.endCard.line2 = $0 }))
            }

            Divider().overlay(Theme.line)
            SectionTitle(text: "Output")
            ValueSlider(title: "Sharpness", value: model.look.sharpen, range: 0...1, defaultValue: ProjectLook.defaultSharpen,
                        format: { $0 < 0.005 ? "Off" : "\(Int(($0 * 100).rounded()))%" }) { model.look.sharpen = $0 }
            Text("On the preview and the final file. A little (25%) by default; drag to the left for none.")
                .font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            QualityPicker(model: model)
        }
    }
}

struct QualityPicker: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 6) {
            ForEach(ExportQuality.allCases, id: \.self) { q in
                let selected = model.look.exportQuality == q
                Button { model.look.exportQuality = q } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selected ? Theme.yellow : Theme.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.label + (q == .hd1080 ? " · default" : "")).font(.system(size: 12, weight: .semibold))
                            Text("\(q.codecLabel) · about \(sizeText(q))").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel2))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Theme.yellow : Theme.line))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    func sizeText(_ q: ExportQuality) -> String {
        let secs = model.montage.totalDuration > 0 ? model.montage.totalDuration : model.maxDuration
        return String(format: "%.0f MB", q.estimatedBytes(seconds: secs) / 1_000_000)
    }
}

struct ExportOptions: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export 9:16 · \(formatTime(model.montage.totalDuration))").font(.system(size: 15, weight: .bold))
            QualityPicker(model: model)
            ValueSlider(title: "Sharpness", value: model.look.sharpen, range: 0...1, defaultValue: ProjectLook.defaultSharpen,
                        format: { $0 < 0.005 ? "Off" : "\(Int(($0 * 100).rounded()))%" }) { model.look.sharpen = $0 }
            Text("Saved in Movies › LiveTake. Low priority: LiveFrame keeps running normally.")
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
            HStack {
                Button("Cancel") { model.exportState = .idle }.buttonStyle(PillButtonStyle())
                Spacer()
                Button { model.export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Controls drawn in SwiftUI (they also render in the CI screenshots)

struct ToggleRow: View {
    let title: String
    var subtitle: String?
    let isOn: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Button { onChange(!isOn) } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink)
                    if let subtitle { Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 0)
                SwitchView(isOn: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SwitchView: View {
    let isOn: Bool
    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? Theme.yellow : Theme.line).frame(width: 34, height: 20)
            Circle().fill(isOn ? Color.black : Theme.soft).frame(width: 14, height: 14).padding(.horizontal, 3)
        }
        .animation(.easeOut(duration: 0.12), value: isOn)
    }
}

/// Slider with its name and value; fills from the centre for −/+ values. Double-click the
/// name to go back to the default.
struct ValueSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let format: (Double) -> String
    let onChange: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.soft)
                    .onTapGesture(count: 2) { onChange(defaultValue) }
                Spacer()
                Text(format(value)).font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(abs(value - defaultValue) < 1e-6 ? Theme.muted : Theme.yellow)
            }
            GeometryReader { g in
                let span = max(1e-9, range.upperBound - range.lowerBound)
                let f = CGFloat((min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / span)
                let zero: CGFloat = range.lowerBound < 0 && range.upperBound > 0 ? CGFloat(-range.lowerBound / span) : 0
                let x = f * g.size.width
                let x0 = zero * g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line).frame(height: 4)
                    Rectangle().fill(Theme.yellow).frame(width: abs(x - x0), height: 4).offset(x: min(x, x0))
                    Circle().fill(Theme.ink).frame(width: 13, height: 13).offset(x: x - 6.5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let p = min(1, max(0, Double(v.location.x / max(1, g.size.width))))
                    var nv = range.lowerBound + p * span
                    if abs(nv - defaultValue) < span * 0.02 { nv = defaultValue } // gentle snap to the default
                    onChange(nv)
                })
            }
            .frame(height: 16)
        }
    }
}

/// Text field in the app; plain text in snapshots (the offscreen renderer can't draw AppKit fields).
struct ThemedField: View {
    let placeholder: String
    @Binding var text: String
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        Group {
            if snapshot {
                Text(text.isEmpty ? placeholder : text)
                    .foregroundStyle(text.isEmpty ? Theme.muted : Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(placeholder, text: $text).textFieldStyle(.plain)
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
    }
}

/// In-app dialog asking for a name (new project, rename).
struct NameDialog: View {
    let title: String
    let initial: String
    let confirm: String
    let onCancel: () -> Void
    let onConfirm: (String) -> Void
    @State private var text = ""
    @State private var ready = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { onCancel() }
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.system(size: 15, weight: .bold))
                ThemedField(placeholder: "Project name", text: $text)
                HStack {
                    Button("Cancel") { onCancel() }.buttonStyle(PillButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(confirm) { onConfirm(text) }.buttonStyle(PillButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 360)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
        }
        .onAppear { if !ready { text = initial; ready = true } }
    }
}

/// In-app confirmation (delete).
struct ConfirmDialog: View {
    let title: String
    let message: String
    let confirm: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { onCancel() }
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.system(size: 15, weight: .bold))
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Cancel") { onCancel() }.buttonStyle(PillButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(confirm) { onConfirm() }.buttonStyle(PillButtonStyle(kind: .danger))
                }
            }
            .padding(22)
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
        }
    }
}
