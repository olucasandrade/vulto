cask "vulto" do
  arch arm: "arm64", intel: "x86_64"

  # Version and checksums are filled from the latest published release.
  version "0.0.2"
  sha256 arm: "19dfa24b4efeb7f54fa8fb8743ee8849d7b7ccad513b1a665e6515a5d10e3c09", intel: "9a5ec746aaab0d0c1ab5f477e99eb89852322314be45de365d719c4b738fca45"

  url "https://github.com/olucasandrade/vulto/releases/download/v#{version}/vulto-#{version}-#{arch}.dmg"
  name "Vulto"
  desc "Personal terminal with Ghostty rendering and an agent panel"
  homepage "https://github.com/olucasandrade/vulto"

  depends_on macos: ">= :sonoma"

  app "Vulto.app"
end
