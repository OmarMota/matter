//
//  SoundStudioView.swift
//  Matter
//
//  Sound Studio in the brand's hard edges: Matter's sounds on the left, the
//  take, its presets and your rolls in the middle, the mix on the right.
//

import SwiftUI

private enum Ink {
  static let chalk = Color(red: 0.957, green: 0.973, blue: 0.914)
  static let page = Color(red: 0.039, green: 0.039, blue: 0.039)
  static let card = Color(red: 0.02, green: 0.02, blue: 0.02)
  static let rec = Color(red: 1, green: 0.271, blue: 0.227)
  static func ink(_ a: Double) -> Color { chalk.opacity(a) }
  static let mono = Font.system(size: 11, design: .monospaced)
}

struct SoundStudioView: View {
  @ObservedObject var state: SoundStudioState

  var body: some View {
    HStack(spacing: 0) {
      sounds.frame(width: 250)
      Rectangle().fill(Ink.ink(0.1)).frame(width: 1)
      center
      Rectangle().fill(Ink.ink(0.1)).frame(width: 1)
      mixPanel.frame(width: 300)
    }
    .background(Ink.page)
    .foregroundStyle(Ink.chalk)
    .preferredColorScheme(.dark)
    .background(shortcuts)
  }

  // MARK: - Matter's sounds

  private var sounds: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("MATTER SOUNDS").font(Ink.mono).tracking(1).foregroundStyle(Ink.ink(0.4))
        .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 6)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(["Captures", "Recording", "Voice", "Other"], id: \.self) { group in
            Text(group.uppercased()).font(.system(size: 9.5, design: .monospaced)).tracking(1).foregroundStyle(Ink.ink(0.3))
              .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
            ForEach(MatterSound.allCases.filter { $0.group == group }) { sound in soundRow(sound) }
          }
          setsSection
        }
        .padding(.bottom, 12)
      }
      Rectangle().fill(Ink.ink(0.1)).frame(height: 1)
      Text("Pick a sound, make it with your mouth or roll one. The square switches it on or off.")
        .font(.system(size: 11.5)).foregroundStyle(Ink.ink(0.4)).padding(16)
    }
  }

  private var setsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("SETS").font(.system(size: 9.5, design: .monospaced)).tracking(1).foregroundStyle(Ink.ink(0.3))
        .padding(.top, 18)
      Text("Your sounds form the working set. Save it to keep it, apply a set to switch.")
        .font(.system(size: 11)).foregroundStyle(Ink.ink(0.45)).fixedSize(horizontal: false, vertical: true)
      TextField("Name, or let the AI pick", text: $state.setName)
        .textFieldStyle(.plain).font(.system(size: 12.5))
        .padding(.horizontal, 8).frame(height: 28)
        .background(Ink.card).overlay(Rectangle().strokeBorder(Ink.ink(0.15)))
      HStack(spacing: 6) {
        Button { state.suggestSetName() } label: {
          Text(state.isNaming ? "Naming…" : "Name with AI").frame(maxWidth: .infinity)
        }
        .buttonStyle(HardButton()).disabled(state.isNaming || state.customized.isEmpty)
        Button { state.saveSet() } label: { Text("Save set").frame(maxWidth: .infinity) }
          .buttonStyle(HardButton(primary: true)).disabled(state.customized.isEmpty)
          .opacity(state.customized.isEmpty ? 0.4 : 1)
      }
      ForEach(state.sets) { set in
        HStack(spacing: 6) {
          VStack(alignment: .leading, spacing: 1) {
            Text(set.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            Text("\(set.sounds.count) SOUNDS").font(.system(size: 9, design: .monospaced)).foregroundStyle(Ink.ink(0.35))
          }
          Spacer(minLength: 4)
          Button("Apply") { state.apply(set) }.buttonStyle(.plain).font(.system(size: 11.5, weight: .medium))
          Button { state.delete(set) } label: { Image(systemName: "trash").font(.system(size: 10)) }
            .buttonStyle(.plain).foregroundStyle(Ink.ink(0.45)).help("Move the set to the Trash")
        }
        .padding(8)
        .background(Ink.card).overlay(Rectangle().strokeBorder(Ink.ink(0.1)))
      }
    }
    .padding(.horizontal, 16)
  }

  private func soundRow(_ sound: MatterSound) -> some View {
    let selected = state.target == sound
    let on = !state.disabled.contains(sound)
    let mine = state.customized.contains(sound)
    return HStack(spacing: 8) {
      Button { state.setEnabled(sound, !on) } label: {
        ZStack {
          Rectangle().strokeBorder(Ink.ink(on ? 0.7 : 0.25))
          if on { Rectangle().fill(Ink.chalk).padding(3) }
        }
        .frame(width: 14, height: 14)
      }
      .buttonStyle(.plain)
      .help(on ? "On: click to mute this sound" : "Off: click to turn it on")
      .accessibilityLabel(on ? "\(sound.title) on" : "\(sound.title) off")
      VStack(alignment: .leading, spacing: 1) {
        Text(sound.title).font(.system(size: 12.5, weight: selected ? .medium : .regular)).lineLimit(1)
        Text(mine ? "YOURS" : "BUILT-IN").font(.system(size: 9, design: .monospaced))
          .foregroundStyle(Ink.ink(mine ? 0.8 : 0.35))
      }
      .opacity(on ? 1 : 0.45)
      Spacer(minLength: 4)
      if mine {
        Button("Reset") { state.reset(sound) }.buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Ink.ink(0.5))
          .help("Back to the built-in sound")
      }
      Button { sound.preview() } label: {
        Image(systemName: "play.fill").font(.system(size: 8)).frame(width: 20, height: 20)
          .overlay(Rectangle().strokeBorder(Ink.ink(0.2)))
      }
      .buttonStyle(.plain)
      .help("Play")
    }
    .padding(.horizontal, 16).padding(.vertical, 6)
    .background(selected ? Ink.ink(0.08) : .clear)
    .overlay(alignment: .leading) { if selected { Rectangle().fill(Ink.chalk).frame(width: 2) } }
    .contentShape(Rectangle())
    .onTapGesture { state.target = sound }
  }

  // MARK: - Take and variants

  private var center: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .center, spacing: 16) {
        recordButton
        VStack(alignment: .leading, spacing: 4) {
          Text(headline).font(.system(size: 20, weight: .medium))
          Text(state.analysis?.summary ?? "Up to 4 seconds. Silence is cut for you.")
            .font(Ink.mono).foregroundStyle(Ink.ink(0.5))
        }
        Spacer()
        if !state.take.isEmpty {
          Button("Play take") { state.playTake() }.buttonStyle(HardButton())
        }
      }

      ZStack(alignment: .leading) {
        Rectangle().fill(Ink.card)
        if state.phase == .recording {
          Rectangle().fill(Ink.rec.opacity(0.85)).frame(width: max(2, CGFloat(state.level) * 400), height: 6)
            .frame(maxHeight: .infinity).padding(.horizontal, 12)
        } else {
          Waveform(samples: state.take.isEmpty ? (state.current ?? []) : state.take, color: Ink.ink(0.55)).padding(12)
        }
      }
      .frame(height: 110)
      .overlay(Rectangle().strokeBorder(Ink.ink(0.1)))

      Text(state.take.isEmpty ? "PRESETS · RECORD A TAKE TO HEAR THEM" : "PRESETS").font(Ink.mono).tracking(1).foregroundStyle(Ink.ink(0.4))
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
          ForEach(SoundDSP.Variant.allCases) { v in
            card(title: v.title, detail: v.detail, samples: state.rendered[v] ?? [], selected: state.selection == .preset(v))
              .onTapGesture { state.select(.preset(v)) }
              .opacity(state.rendered[v] == nil ? 0.4 : 1)
              .disabled(state.rendered[v] == nil)
          }
          ForEach(state.rolls) { roll in
            card(title: roll.title, detail: "\(roll.variant.title), rolled", samples: roll.samples, selected: state.selection == .rolled(roll.id))
              .overlay(alignment: .topTrailing) {
                Button { state.removeRoll(roll.id) } label: {
                  Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).foregroundStyle(Ink.ink(0.5)).help("Remove this roll")
              }
              .onTapGesture { state.select(.rolled(roll.id)) }
          }
          Button { state.generate() } label: {
            VStack(alignment: .leading, spacing: 8) {
              Image(systemName: "plus").font(.system(size: 24, weight: .regular)).frame(height: 44)
              Text("Generate").font(.system(size: 14, weight: .medium))
              Text(state.take.isEmpty ? "Add a sound rolled from scratch (⌘G)" : "Add a variation of your take (⌘G)")
                .font(.system(size: 11.5)).foregroundStyle(Color.black.opacity(0.6)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .foregroundStyle(Color.black)
            .background(Ink.chalk)
          }
          .buttonStyle(.plain)
        }
      }
      if let message = state.message {
        Text(message).font(.system(size: 12.5)).foregroundStyle(Ink.ink(0.7))
      }
      Text("⌘R RECORD · ⌘G ROLL · ⌘P PLAY · ⌘↩ USE FOR “\(state.target.title.uppercased())”")
        .font(Ink.mono).foregroundStyle(Ink.ink(0.35))
    }
    .padding(20)
  }

  private func card(title: String, detail: String, samples: [Float], selected: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Waveform(samples: samples, color: selected ? Ink.chalk : Ink.ink(0.45)).frame(height: 44)
      Text(title).font(.system(size: 14, weight: .medium))
      Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.ink(0.5)).lineLimit(2)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(selected ? Ink.ink(0.08) : Ink.card)
    .overlay(Rectangle().strokeBorder(selected ? Ink.ink(0.6) : Ink.ink(0.1)))
    .contentShape(Rectangle())
  }

  private var headline: String {
    switch state.phase {
    case .recording: "Listening… click again to stop"
    case .processing: "Reading your sound…"
    case .idle:
      state.take.isEmpty && !state.rolls.isEmpty ? "Rolled from scratch: roll more or use one"
        : state.take.isEmpty ? "Make the sound for “\(state.target.title)”, or roll one" : "Pick the one that works"
    }
  }

  private var recordButton: some View {
    Button { state.toggleRecording() } label: {
      ZStack {
        Rectangle().fill(state.phase == .recording ? Ink.rec : Ink.chalk)
        if state.phase == .recording {
          Rectangle().fill(.white).frame(width: 14, height: 14)
        } else {
          Rectangle().fill(Ink.rec).frame(width: 16, height: 16)
        }
      }
      .frame(width: 56, height: 56)
    }
    .buttonStyle(.plain)
    .disabled(state.phase == .processing)
    .help(state.phase == .recording ? "Stop (⌘R)" : "Record (⌘R)")
  }

  // MARK: - Mix

  private var mixPanel: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(state.isRolled ? "MIX · THIS ROLL ONLY" : "MIX · ALL PRESETS").font(Ink.mono).tracking(1).foregroundStyle(Ink.ink(0.4)).padding(.bottom, 4)
      MatterSlider(label: "Pitch", value: $state.mix.pitch, range: -12...12, format: { $0 == 0 ? "0 st" : String(format: "%+.0f st", $0) })
      MatterSlider(label: "Length", value: $state.mix.length, range: 50...200, step: 5, format: { "\(Int($0))%" })
      MatterSlider(label: "Brightness", value: $state.mix.brightness, range: 0...100)
      MatterSlider(label: "Body", value: $state.mix.body, range: -9...9, format: { String(format: "%+.0f dB", $0) })
      MatterSlider(label: "Space", value: $state.mix.space, range: 0...100)
      MatterSlider(label: "Punch", value: $state.mix.punch, range: 0...100)
      MatterSlider(label: "Timbre", value: $state.mix.timbre, range: 0...100)
      MatterSlider(label: "Level", value: $state.mix.level, range: -18...(-1), format: { "\(Int($0)) dB" })
      Button("Reset mix") { state.mix = SoundDSP.Mix() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Ink.ink(0.5))
        .padding(.top, 2)
      Spacer()
      Button { state.useForTarget() } label: {
        Text("Use for “\(state.target.title)”").frame(maxWidth: .infinity)
      }
      .buttonStyle(HardButton(primary: true))
      .disabled(state.current == nil)
      .opacity(state.current == nil ? 0.4 : 1)
      HStack(spacing: 8) {
        Button { state.exportWAV() } label: { Text("Save WAV…").frame(maxWidth: .infinity) }
          .buttonStyle(HardButton()).disabled(state.current == nil)
        Button { state.sendToVideoProducer() } label: { Text("Video Producer").frame(maxWidth: .infinity) }
          .buttonStyle(HardButton()).disabled(state.current == nil)
      }
      .opacity(state.current == nil ? 0.4 : 1)
    }
    .padding(18)
  }

  private var shortcuts: some View {
    ZStack {
      Button("") { state.toggleRecording() }.keyboardShortcut("r", modifiers: .command)
      Button("") { state.play() }.keyboardShortcut("p", modifiers: .command)
      Button("") { state.useForTarget() }.keyboardShortcut(.return, modifiers: .command)
      Button("") { state.generate() }.keyboardShortcut("g", modifiers: .command)
    }
    .hidden().frame(width: 0, height: 0)
  }
}

/// Hard-edged button: chalk fill for the main action, hairline otherwise.
private struct HardButton: ButtonStyle {
  var primary = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .padding(.horizontal, 14).frame(height: 36)
      .foregroundStyle(primary ? Color.black : Ink.chalk)
      .background(primary ? Ink.chalk.opacity(configuration.isPressed ? 0.8 : 1) : Ink.ink(configuration.isPressed ? 0.12 : 0.05))
      .overlay(Rectangle().strokeBorder(primary ? Color.clear : Ink.ink(0.15)))
  }
}

/// Min/max per column, centred.
private struct Waveform: View {
  let samples: [Float]
  let color: Color

  var body: some View {
    Canvas { context, size in
      guard !samples.isEmpty else {
        context.fill(Path(CGRect(x: 0, y: size.height / 2, width: size.width, height: 1)), with: .color(color.opacity(0.4)))
        return
      }
      let columns = max(1, Int(size.width / 2))
      let per = max(1, samples.count / columns)
      var path = Path()
      for c in 0..<columns {
        let start = c * per
        guard start < samples.count else { break }
        let slice = samples[start..<min(samples.count, start + per)]
        let hi = CGFloat(slice.max() ?? 0), lo = CGFloat(slice.min() ?? 0)
        let x = CGFloat(c) * 2
        path.addRect(CGRect(x: x, y: size.height / 2 - hi * size.height / 2, width: 1.2, height: max(1, (hi - lo) * size.height / 2)))
      }
      context.fill(path, with: .color(color))
    }
  }
}
