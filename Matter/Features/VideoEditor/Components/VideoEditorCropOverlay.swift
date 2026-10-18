//
//  VideoEditorCropOverlay.swift
//  Matter
//
//  Custom size is a crop of the picture (brand/editor.html): a chalk frame over the
//  recording with eight square handles inside it (so they stay grabbable at the
//  picture's edges), the rest dimmed, thirds inside, and the size in source pixels
//  in a chalk tag. Drag inside to move it. The bar under the picture locks an
//  aspect, takes exact pixels, and resets.
//
//  The crop lives in `ExportSettings.cropRect`, in source pixels, and applies to
//  the source picture: the export crops first, then zooms and frames the result.
//

import SwiftUI

// MARK: - Overlay

struct VideoEditorCropOverlay: View {
  @ObservedObject var state: VideoEditorState
  /// Size the recording is displayed at; the overlay maps source pixels onto it.
  let displaySize: CGSize

  private static let handleSize: CGFloat = 14

  @State private var dragStart: CGRect?

  private enum Handle: CaseIterable {
    case nw, n, ne, e, se, s, sw, w

    var includesWest: Bool { self == .nw || self == .w || self == .sw }
    var includesEast: Bool { self == .ne || self == .e || self == .se }
    var includesNorth: Bool { self == .nw || self == .n || self == .ne }
    var includesSouth: Bool { self == .sw || self == .s || self == .se }
  }

  private var naturalSize: CGSize { state.naturalSize }

  private var scale: CGFloat {
    naturalSize.width > 0 ? displaySize.width / naturalSize.width : 1
  }

  /// The crop in source pixels (the whole frame when none is set yet).
  private var crop: CGRect {
    state.exportSettings.cropRect.map { VideoEditorExportLayout.clampedCrop($0, in: naturalSize) }
      ?? CGRect(origin: .zero, size: naturalSize)
  }

  var body: some View {
    let frame = CGRect(
      x: crop.minX * scale,
      y: crop.minY * scale,
      width: crop.width * scale,
      height: crop.height * scale
    )

    ZStack(alignment: .topLeading) {
      // Everything outside the crop dims.
      Path { path in
        path.addRect(CGRect(origin: .zero, size: displaySize))
        path.addRect(frame)
      }
      .fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
      .allowsHitTesting(false)

      ZStack(alignment: .topLeading) {
        thirds
        Rectangle()
          .strokeBorder(EditorBrand.chalk, lineWidth: 2)
          .allowsHitTesting(false)

        Text(verbatim: "\(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))")
          .font(EditorBrand.mono(11))
          .foregroundStyle(Color.black)
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(EditorBrand.chalk)
          .fixedSize()
          .offset(x: 20, y: 6)
          .allowsHitTesting(false)

        ForEach(Handle.allCases, id: \.self) { handle in
          handleView(handle, in: frame.size)
        }
      }
      .frame(width: frame.width, height: frame.height)
      .contentShape(Rectangle())
      .gesture(dragGesture(for: nil))
      .onHover { inside in
        if inside { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
      }
      .offset(x: frame.minX, y: frame.minY)
    }
    .frame(width: displaySize.width, height: displaySize.height, alignment: .topLeading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.VideoEditor.cropAccessibilityLabel)
  }

  private var thirds: some View {
    Canvas { context, size in
      var path = Path()
      for fraction in [1.0 / 3.0, 2.0 / 3.0] {
        path.addRect(CGRect(x: size.width * fraction, y: 0, width: 1, height: size.height))
        path.addRect(CGRect(x: 0, y: size.height * fraction, width: size.width, height: 1))
      }
      context.fill(path, with: .color(EditorBrand.ink(0.35)))
    }
    .allowsHitTesting(false)
  }

  private func handleView(_ handle: Handle, in size: CGSize) -> some View {
    let side = Self.handleSize
    let x: CGFloat = handle.includesWest ? 0 : (handle.includesEast ? size.width - side : size.width / 2 - side / 2)
    let y: CGFloat = handle.includesNorth ? 0 : (handle.includesSouth ? size.height - side : size.height / 2 - side / 2)
    return Rectangle()
      .fill(EditorBrand.chalk)
      .frame(width: side, height: side)
      .contentShape(Rectangle().inset(by: -3))
      .offset(x: x, y: y)
      .highPriorityGesture(dragGesture(for: handle))
      .onHover { inside in
        guard inside else { return }
        switch handle {
        case .n, .s: NSCursor.resizeUpDown.set()
        case .e, .w: NSCursor.resizeLeftRight.set()
        default: NSCursor.crosshair.set()
        }
      }
  }

  // MARK: - Dragging

  /// Move (handle nil) or resize from a handle. Deltas are in display points and
  /// convert to source pixels; an aspect lock keeps its ratio.
  private func dragGesture(for handle: Handle?) -> some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .global)
      .onChanged { value in
        let start = dragStart ?? crop
        if dragStart == nil { dragStart = start }
        let dx = value.translation.width / max(scale, 0.0001)
        let dy = value.translation.height / max(scale, 0.0001)
        let next = handle.map { resized(start, by: CGSize(width: dx, height: dy), from: $0) }
          ?? moved(start, by: CGSize(width: dx, height: dy))
        apply(next)
      }
      .onEnded { _ in dragStart = nil }
  }

  private func moved(_ rect: CGRect, by delta: CGSize) -> CGRect {
    CGRect(
      x: max(0, min(naturalSize.width - rect.width, rect.minX + delta.width)),
      y: max(0, min(naturalSize.height - rect.height, rect.minY + delta.height)),
      width: rect.width,
      height: rect.height
    )
  }

  private func resized(_ start: CGRect, by delta: CGSize, from handle: Handle) -> CGRect {
    let minimum = VideoEditorExportLayout.minimumCropSide
    var x = start.minX, y = start.minY, width = start.width, height = start.height
    if handle.includesWest {
      let newX = max(0, min(start.maxX - minimum, start.minX + delta.width))
      width = start.maxX - newX
      x = newX
    }
    if handle.includesEast {
      width = max(minimum, min(naturalSize.width - start.minX, start.width + delta.width))
    }
    if handle.includesNorth {
      let newY = max(0, min(start.maxY - minimum, start.minY + delta.height))
      height = start.maxY - newY
      y = newY
    }
    if handle.includesSouth {
      height = max(minimum, min(naturalSize.height - start.minY, start.height + delta.height))
    }
    if let aspect = state.cropAspect {
      // Keep the ratio, driven by whichever side moved.
      if handle == .n || handle == .s { width = height * aspect } else { height = width / aspect }
      if x + width > naturalSize.width { width = naturalSize.width - x; height = width / aspect }
      if y + height > naturalSize.height { height = naturalSize.height - y; width = height * aspect }
      if handle.includesNorth { y = start.maxY - height }
      if handle.includesWest { x = start.maxX - width }
    }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  private func apply(_ rect: CGRect) {
    var settings = state.exportSettings
    settings.cropRect = VideoEditorExportLayout.clampedCrop(rect, in: naturalSize)
    guard settings != state.exportSettings else { return }
    state.updateExportSettings(settings)
  }
}

// MARK: - Crop Bar

/// Under the picture while Custom is chosen: ASPECT, SIZE (W × H) and reset.
struct VideoEditorCropBar: View {
  @ObservedObject var state: VideoEditorState

  @State private var widthText = ""
  @State private var heightText = ""
  @FocusState private var focusedField: Field?

  private enum Field { case width, height }

  /// Aspect presets: nil is Free.
  private static let aspects: [(title: String, ratio: CGFloat?)] = [
    (L10n.VideoEditor.cropAspectFree, nil),
    ("16:9", 16.0 / 9.0),
    ("9:16", 9.0 / 16.0),
    ("1:1", 1),
    ("4:5", 4.0 / 5.0),
  ]

  private var crop: CGRect {
    state.exportSettings.cropRect.map { VideoEditorExportLayout.clampedCrop($0, in: state.naturalSize) }
      ?? CGRect(origin: .zero, size: state.naturalSize)
  }

  var body: some View {
    HStack(spacing: 10) {
      EditorCaption(text: L10n.VideoEditor.cropAspectLabel)
      EditorSegmented(
        items: Self.aspects.enumerated().map { index, aspect in
          .init(option: index, title: aspect.title)
        },
        selection: Self.aspects.firstIndex { ratioMatches($0.ratio, state.cropAspect) },
        height: 30
      ) { index in
        setAspect(Self.aspects[index].ratio)
      }

      EditorCaption(text: L10n.VideoEditor.sizeLabel)
      numberField($widthText, field: .width, label: L10n.VideoEditor.cropWidth)
      Text(verbatim: "×")
        .font(EditorBrand.mono(12))
        .foregroundStyle(EditorBrand.ink40)
      numberField($heightText, field: .height, label: L10n.VideoEditor.cropHeight)

      Button {
        state.cropAspect = nil
        apply(CGRect(origin: .zero, size: state.naturalSize))
      } label: {
        Image(systemName: "arrow.counterclockwise")
          .font(.system(size: 12, weight: .medium))
      }
      .buttonStyle(EditorIconButtonStyle(size: 30))
      .help(L10n.VideoEditor.resetCrop)
      .accessibilityLabel(L10n.VideoEditor.resetCrop)
    }
    .onAppear(perform: syncFields)
    .onChange(of: state.exportSettings.cropRect) { _ in syncFields() }
  }

  private func numberField(_ text: Binding<String>, field: Field, label: String) -> some View {
    TextField(label, text: text)
      .textFieldStyle(.plain)
      .font(EditorBrand.mono(12))
      .foregroundStyle(EditorBrand.chalk)
      .multilineTextAlignment(.leading)
      .padding(.horizontal, 8)
      .frame(width: 70, height: 30)
      .background(EditorBrand.deep, in: Radius.controlRect(forHeight: 30))
      .overlay(
        Radius.controlRect(forHeight: 30).strokeBorder(focusedField == field ? EditorBrand.soft : EditorBrand.hairline, lineWidth: 1)
      )
      .focused($focusedField, equals: field)
      .onSubmit { commit(field) }
      .onChange(of: focusedField) { newValue in
        if newValue != field { commit(field) }
      }
      .accessibilityLabel(label)
  }

  private func ratioMatches(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): true
    case let (lhs?, rhs?): abs(lhs - rhs) < 0.001
    default: false
    }
  }

  /// Lock an aspect: the largest crop of that ratio, centred on the current one.
  private func setAspect(_ ratio: CGFloat?) {
    state.cropAspect = ratio
    guard let ratio else { return }
    apply(VideoEditorExportLayout.largestCrop(aspect: ratio, centredOn: crop, in: state.naturalSize))
  }

  private func commit(_ field: Field) {
    let text = field == .width ? widthText : heightText
    guard let value = Double(text.trimmingCharacters(in: .whitespaces)) else {
      syncFields()
      return
    }
    let natural = state.naturalSize
    var rect = crop
    let pixels = max(VideoEditorExportLayout.minimumCropSide, CGFloat(value.rounded()))
    if field == .width {
      rect.size.width = min(natural.width - rect.minX, pixels)
      if let aspect = state.cropAspect { rect.size.height = min(natural.height - rect.minY, rect.width / aspect) }
    } else {
      rect.size.height = min(natural.height - rect.minY, pixels)
      if let aspect = state.cropAspect { rect.size.width = min(natural.width - rect.minX, rect.height * aspect) }
    }
    apply(rect)
    syncFields()
  }

  private func apply(_ rect: CGRect) {
    var settings = state.exportSettings
    settings.cropRect = VideoEditorExportLayout.clampedCrop(rect, in: state.naturalSize)
    guard settings != state.exportSettings else { return }
    state.updateExportSettings(settings)
  }

  private func syncFields() {
    if focusedField != .width { widthText = "\(Int(crop.width.rounded()))" }
    if focusedField != .height { heightText = "\(Int(crop.height.rounded()))" }
  }
}
