//
//  MockupControlsSection.swift
//  Matter
//
//  Sidebar section for mockup 3D controls
//

import SwiftUI

/// Sidebar section with mockup controls when mockup tool is selected
struct MockupControlsSection: View {
    @ObservedObject var state: AnnotateState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            rotationSection
            perspectiveSection
            resetButton
        }
    }

    // MARK: - Rotation Section

    private var rotationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SidebarSectionHeader(title: L10n.Common.rotation)

            MockupSlider(
                label: L10n.AnnotateUI.xAxis,
                value: $state.mockupRotationX,
                range: -45...45,
                format: "%.1f°"
            )

            MockupSlider(
                label: L10n.AnnotateUI.yAxis,
                value: $state.mockupRotationY,
                range: -45...45,
                format: "%.1f°"
            )

            MockupSlider(
                label: L10n.AnnotateUI.zAxis,
                value: $state.mockupRotationZ,
                range: -180...180,
                format: "%.1f°"
            )
        }
    }

    // MARK: - Perspective Section

    private var perspectiveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SidebarSectionHeader(title: L10n.Common.perspective)

            MockupSlider(
                label: L10n.AnnotateUI.depth,
                value: $state.mockupPerspective,
                range: 0.1...1.0,
                format: "%.2f"
            )
        }
    }

    // MARK: - Reset Button

    private var resetButton: some View {
        Button {
            state.resetMockup()
        } label: {
            Text(L10n.AnnotateUI.resetMockup)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.1))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Mockup Slider Component

struct MockupSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        MatterSlider(
            label: label, value: $value, range: range,
            step: format.contains(".2") ? 0.01 : format.contains(".1") ? 0.5 : 1,
            format: { String(format: format, $0) }, height: 22, ink: .primary, fontSize: 11
        )
    }
}

#Preview {
    MockupControlsSection(state: AnnotateState())
        .frame(width: 240)
        .padding()
}
