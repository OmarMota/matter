//
//  PreferencesAboutSettingsView.swift
//  Matter
//

import AppKit
import SwiftUI

struct AboutSettingsView: View {
  private var appVersion: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    return "\(version) (\(build))"
  }

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 20) {
          heroSection
          infoCard
          Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
        .padding(.horizontal, 28)
        .padding(.vertical, 28)
      }
    }
  }

  private var heroSection: some View {
    VStack(spacing: 10) {
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: 96, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)) // radius-lint:allow — clips the app icon bitmap; matches the icon's own corner
        .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)

      VStack(spacing: 3) {
        Text(verbatim: "Matter")
          .font(.system(size: 24, weight: .bold, design: .rounded))
          .foregroundStyle(Color.primary)
        Text("A private, local-first creative workstation for macOS.")
          .font(.subheadline)
          .foregroundStyle(Color.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 420)
      }

      Text(appVersion)
        .font(.system(size: 11))
        .foregroundStyle(Color.secondary)
        .textSelection(.enabled)
      .padding(.top, 6)
    }
    .padding(.bottom, 4)
  }

  private var infoCard: some View {
    VStack(spacing: 0) {
      row("Version", value: appVersion)
      divider
      row("Made by", value: "Omar Mootamri")
      divider
      VStack(alignment: .leading, spacing: 4) {
        Text("Built on Snapzy")
          .font(.system(size: 13))
          .foregroundStyle(Color.primary)
        Text("Native macOS capture, recording and editing infrastructure by Trong Duong Duc, used under the BSD 3-Clause License.")
          .font(.system(size: 11))
          .foregroundStyle(Color.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    }
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04))
    }
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .frame(maxWidth: 480)
  }

  private func row(_ label: String, value: String) -> some View {
    HStack {
      Text(label).font(.system(size: 13)).foregroundStyle(Color.primary)
      Spacer()
      Text(value).font(.system(size: 12)).foregroundStyle(Color.secondary).textSelection(.enabled)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private var divider: some View {
    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.horizontal, 12)
  }
}

#Preview {
  AboutSettingsView().frame(width: 700, height: 600)
}
