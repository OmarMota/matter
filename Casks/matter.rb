cask "matter" do
  version "1.31.0"
  sha256 "e39600eedf17434ba4f681b93a0d649472b15d72e4d900cf06d791f22ecf6382"

  url "https://github.com/duongductrong/Matter/releases/download/v#{version}/Matter-v#{version}.dmg"
  name "Matter"
  desc "Native macOS screenshots, recording, annotation, and editing from the menu bar"
  homepage "https://github.com/duongductrong/Matter"

  depends_on macos: :ventura

  app "Matter.app"

  zap trash: [
    "~/Library/Application Support/Matter",
    "~/Library/Preferences/Matter.plist",
    "~/Library/Caches/Matter",
  ]

  # NOTE (pre-notarization): Matter was previously unsigned — kept for reference.
  # Uncomment if a future build ships without Developer ID notarization.
  # caveats <<~EOS
  #   Matter is not signed with an Apple Developer ID certificate.
  #   On first launch, macOS may block the app. To open it:
  #     Right-click Matter.app → Open → Open
  #   Or run:
  #     xattr -cr /Applications/Matter.app
  # EOS

  caveats <<~EOS
    Matter is signed and notarized by Apple (Developer ID).
    On first launch, grant Screen Recording permission when prompted in System Settings.
  EOS
end
