class ObsSyphon < Formula
  desc "OBS Studio plugin for sending video to other apps via Syphon"
  homepage "https://github.com/ryrotella/obs-syphon-plugin"
  license "GPL-2.0-or-later"

  # Stable: uncomment and update when you tag a release
  url "https://github.com/ryrotella/obs-syphon-plugin/archive/refs/tags/v1.0.0.tar.gz"
  sha256 "a8d671e46a7fb795ec1090ff22ce85b79c7292280c39c36a76fdbcfb5b67f0c2"
  version "1.0.0"

  head "https://github.com/ryrotella/obs-syphon-plugin.git", branch: "main"

  depends_on :macos
  depends_on "cmake" => :build
  depends_on "simde"

  resource "obs-studio-src" do
    url "https://github.com/obsproject/obs-studio/archive/refs/tags/32.1.1.tar.gz"
    sha256 "800a394671770794d8a453d3939b38605971b08e89634160f28c74ca62f62492"
  end

  def install
    obs_app = Pathname("/Applications/OBS.app")
    unless obs_app.exist?
      odie "OBS Studio must be installed at /Applications/OBS.app\n" \
           "Install it from https://obsproject.com or: brew install --cask obs"
    end

    syphon_fw = obs_app/"Contents/Frameworks/Syphon.framework"
    unless syphon_fw.exist?
      odie "Syphon.framework not found in OBS.app — is your OBS installation complete?"
    end

    # Stage OBS source headers for the build
    (buildpath/"deps/obs-studio-src").install resource("obs-studio-src")

    # Symlink Syphon.framework from OBS.app into deps/
    ln_s syphon_fw, buildpath/"deps/Syphon.framework"

    system "cmake", "-B", "build",
           "-DCMAKE_BUILD_TYPE=Release",
           "-DCMAKE_OSX_DEPLOYMENT_TARGET=12.0",
           "-DOBS_PLUGIN_DIR=#{prefix}/obs-syphon"
    system "cmake", "--build", "build"

    # Install the .plugin bundle to the formula prefix
    prefix.install "build/obs-syphon.plugin"
  end

  def post_install
    obs_plugins = Pathname("#{Dir.home}/Library/Application Support/obs-studio/plugins")
    obs_plugins.mkpath
    target = obs_plugins/"obs-syphon.plugin"

    # Symlink from Homebrew prefix into OBS plugins directory
    target.unlink if target.symlink? || target.exist?
    target.make_symlink(prefix/"obs-syphon.plugin")
  end

  def caveats
    <<~EOS
      obs-syphon has been linked into the OBS plugins directory:
        ~/Library/Application Support/obs-studio/plugins/obs-syphon.plugin

      Restart OBS Studio to load the plugin.

      To unlink without uninstalling:
        rm ~/Library/Application\\ Support/obs-studio/plugins/obs-syphon.plugin
    EOS
  end

  test do
    assert_predicate prefix/"obs-syphon.plugin/Contents/MacOS/obs-syphon", :exist?
  end
end
