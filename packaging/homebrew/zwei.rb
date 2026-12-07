cask "zwei" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/@REPO@/releases/download/v#{version}/Zwei-#{version}-macos-@ARCH@.tar.gz"
  name "Zwei"
  desc "Launcher, switcher and automation for macOS, scriptable in Lua"
  homepage "https://github.com/@REPO@"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: ">= :tahoe"
  depends_on arch: :@CASK_ARCH@

  app "Zwei.app"
  binary "#{appdir}/Zwei.app/Contents/Helpers/zwei"

  uninstall quit:       "net.computatorium.zwei",
            login_item: "Zwei"

  zap trash: [
    "~/.config/zwei",
    "~/.local/share/zwei",
    "~/Library/Preferences/net.computatorium.zwei.plist",
    "~/Library/Preferences/dev.zwei.app.plist",
  ]
end
