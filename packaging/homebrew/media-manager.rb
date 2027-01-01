cask "media-manager" do
  version "0.1.0"
  sha256 "REPLACE_WITH_RELEASE_SHA256"

  url "https://github.com/SteveSorensen/MediaManager/releases/download/v#{version}/MediaManager-v#{version}-macos.zip"
  name "Media Manager"
  desc "Native macOS folder compare, sync, and file-level merge utility"
  homepage "https://github.com/SteveSorensen/MediaManager"

  depends_on macos: ">= :sequoia"

  app "Media Manager.app"
  binary "#{appdir}/Media Manager.app/Contents/MacOS/mediamanager"

  zap trash: [
    "~/Library/Application Support/MediaManager",
    "~/Library/Preferences/com.stevesorensen.MediaManager.plist",
  ]
end
