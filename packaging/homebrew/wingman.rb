cask "wingman" do
  version "0.1.0"
  sha256 :no_check # [TODO: replace with shasum -a 256 from v0.1.0 release DMG]

  url "https://github.com/verluna/wingman/releases/download/v#{version}/Wingman-#{version}.dmg"
  name "Wingman"
  desc "Open-source macOS meeting copilot with on-device transcription and zero bots"
  homepage "https://verluna.de/wingman"

  depends_on macos: ">= :sonoma"

  app "Wingman.app"

  zap trash: [
    "~/.config/wingman",
    "~/Library/Application Support/Wingman",
    "~/Library/Logs/Wingman",
    "~/Library/Preferences/com.verluna.wingman.plist",
  ]
end
