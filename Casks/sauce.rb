cask "sauce" do
  version "0.2.0"
  sha256 "68e18ebc9025e23b1f8b9e412bac9ec4d52bc5e8a4782952c5454b18775f0d9f"

  url "https://github.com/mtkl6/sauce/releases/download/v#{version}/Sauce-#{version}-arm64.zip"
  name "Sauce"
  desc "Menu bar organizer and system monitor"
  homepage "https://github.com/mtkl6/sauce"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "Sauce.app"
end
