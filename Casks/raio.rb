cask "raio" do
  version "0.0.1"
  # TODO(verify) Replace :no_check with the SHA-256 of the first published archive.
  sha256 :no_check

  # TODO(verify) The archive URL is reserved for the first GitHub release.
  url "https://github.com/olucasandrade/raio/releases/download/v#{version}/raio-#{version}-arm64.zip"
  name "Raio"
  desc "Personal terminal with Ghostty rendering and an agent panel"
  homepage "https://github.com/olucasandrade/raio"

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "raio.app", target: "Raio.app"
end
