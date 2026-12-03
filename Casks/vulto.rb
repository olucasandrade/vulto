cask "vulto" do
  arch arm: "arm64", intel: "x86_64"

  # Version and checksums are filled from the latest published release.
  version "0.0.1"
  sha256 arm: "78fd60afb3548fb28a18e401d1d4b235badb0f1d4f83f340f775cad405d0ae5d", intel: "329df3132c9445e8534f1527d8bec8d0a645ef8a2aafae56ed955519f43d15dd"

  url "https://github.com/olucasandrade/vulto/releases/download/v#{version}/vulto-#{version}-#{arch}.dmg"
  name "Vulto"
  desc "Personal terminal with Ghostty rendering and an agent panel"
  homepage "https://github.com/olucasandrade/vulto"

  depends_on macos: ">= :sonoma"

  app "Vulto.app"
end
