cask "antigravity-usage-monitor" do
  version "0.6.2"
  sha256 "8b7082d62297a17a7a5ef9b3b1f9273df81c51db7fe26feadeef5758e7c87c3e"

  url "https://github.com/cassianpan/antigravity-usage-monitor/releases/download/v#{version}/AntigravityUsageMonitor-#{version}-macOS-arm64.zip"
  name "Antigravity Usage Monitor"
  desc "Native macOS menu bar app for Google Antigravity quotas, cache hit rate, and token usage"
  homepage "https://github.com/cassianpan/antigravity-usage-monitor"

  depends_on macos: :sequoia
  depends_on arch: :arm64

  app "Antigravity Usage Monitor.app"

  postflight_steps do
    run "/usr/bin/xattr",
        args:         ["-dr", "com.apple.quarantine", "{{appdir}}/Antigravity Usage Monitor.app"],
        sudo:         false,
        must_succeed: false
  end

  zap trash: [
    "~/Library/Application Support/AntigravityUsageMonitor",
    "~/Library/Preferences/com.cassian.antigravity-usage-monitor.plist",
    "~/.gemini/config/plugins/antigravity-usage-monitor",
    "~/.gemini/antigravity/plugin_data/antigravity-usage-monitor",
    "~/.gemini/antigravity-cli/plugin_data/antigravity-usage-monitor",
  ]

  caveats <<~EOS
    This app is ad-hoc self-signed (not notarized by Apple).
    Homebrew automatically cleared the quarantine attribute during installation so you can open it directly.
  EOS
end
