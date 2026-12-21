# Homebrew cask for nightly builds. Lives in github.com/tammaroivan/homebrew-tap as Casks/cuttle@nightly.rb;
# .github/workflows/nightly.yml writes the version (the build number) and sha256 and pushes it on each nightly.
cask "cuttle@nightly" do
  version "20261221.0147"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/tammaroivan/cuttle/releases/download/nightly-#{version.dots_to_hyphens}/Cuttle-nightly-#{version.dots_to_hyphens}.zip"
  name "Cuttle Nightly"
  desc "Masks personal data and secrets in text you paste (nightly builds)"
  homepage "https://github.com/tammaroivan/cuttle"

  livecheck do
    skip "Updated by the nightly workflow"
  end

  conflicts_with cask: "cuttle"
  depends_on macos: :ventura

  app "Cuttle.app"

  # Same as the release cask: signed with Cuttle's own certificate, not notarised.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Cuttle.app"]
  end

  uninstall quit: "com.ivantammaro.cuttle"

  zap trash: "~/Library/Preferences/com.ivantammaro.cuttle.plist"

  caveats <<~EOS
    Nightlies are builds of work in progress. Update with
      brew update && brew upgrade --cask cuttle@nightly
    and go back to releases with
      brew uninstall --cask cuttle@nightly && brew install --cask tammaroivan/tap/cuttle
    Settings and the Accessibility grant carry over either way.
  EOS
end
