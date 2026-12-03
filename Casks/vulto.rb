cask "vulto" do
  arch arm: "arm64", intel: "x86_64"

  # Version and checksums are filled from the latest published release.
  version "0.0.1"
  sha256 arm: :no_check, intel: :no_check

  url "https://github.com/olucasandrade/vulto/releases/download/v#{version}/vulto-#{version}-#{arch}.dmg"
  name "Vulto"
  desc "Personal terminal with Ghostty rendering and an agent panel"
  homepage "https://github.com/olucasandrade/vulto"

  depends_on macos: ">= :sonoma"

  app "Vulto.app"
end
