cask "sauce" do
  version "0.1.0"
  sha256 "24ca39956dbb7725ef2d956b5017b9048005593d9370642830f7a1e7caf2db13"

  url "https://github.com/mtkl6/sauce/releases/download/v#{version}/Sauce-#{version}-arm64.zip"
  name "Sauce"
  desc "Menu bar organizer and system monitor"
  homepage "https://github.com/mtkl6/sauce"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "Sauce.app"
end
