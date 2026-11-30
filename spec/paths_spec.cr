require "./spec_helper"

describe Garnet::Storage::Paths do
  it "follows each platform's data and cache conventions" do
    env = {"HOME" => "/home/ana", "APPDATA" => "C:\\Users\\ana\\AppData\\Roaming", "LOCALAPPDATA" => "C:\\Users\\ana\\AppData\\Local"}
    paths = Garnet::Storage::Paths
    paths.data("game", platform: :mac_os, env: env).to_s.should eq("/home/ana/Library/Application Support/game")
    paths.cache("game", platform: :mac_os, env: env).to_s.should eq("/home/ana/Library/Caches/game")
    paths.data("game", platform: :ios, env: env).to_s.should eq("/home/ana/Library/Application Support/game")
    paths.data("game", platform: :linux, env: env).to_s.should eq("/home/ana/.local/share/game")
    paths.cache("game", platform: :linux, env: env).to_s.should eq("/home/ana/.cache/game")
    paths.data("Game", organization: "Studio", platform: :windows, env: env).to_s.should eq("C:\\Users\\ana\\AppData\\Roaming\\Studio\\Game")
    paths.cache("Game", platform: :windows, env: env).to_s.should eq("C:\\Users\\ana\\AppData\\Local\\Game\\Cache")
  end

  it "honours absolute XDG variables and Windows profile fallbacks" do
    paths = Garnet::Storage::Paths
    paths.data("game", platform: :linux, env: {"HOME" => "/h", "XDG_DATA_HOME" => "/data"}).to_s.should eq("/data/game")
    paths.data("game", platform: :linux, env: {"HOME" => "/h", "XDG_DATA_HOME" => "relative"}).to_s.should eq("/h/.local/share/game")
    paths.data("game", platform: :windows, env: {"USERPROFILE" => "C:\\Users\\bo"}).to_s.should eq("C:\\Users\\bo\\AppData\\Roaming\\game")
    expect_raises(Garnet::Storage::Error, /HOME/) { paths.data("game", platform: :linux, env: {} of String => String) }
  end

  it "rejects names that are not a single path segment" do
    ["", "..", ".hidden", "a/b", "a\\b", "c:x"].each do |name|
      expect_raises(Garnet::Storage::Error) { Garnet::Storage::Paths.data(name, env: {"HOME" => "/h"}) }
    end
    Garnet::Storage::Platform.current.should be_a(Garnet::Storage::Platform)
  end
end

describe "Garnet::Storage.write_atomic" do
  it "creates directories, replaces files and leaves no temporary files" do
    with_temp_dir do |dir|
      path = dir / "nested" / "file.txt"
      Garnet::Storage.write_atomic(path, "one")
      Garnet::Storage.write_atomic(path, "two".to_slice)
      File.read(path).should eq("two")
      Dir.children(dir / "nested").should eq(["file.txt"])
      Garnet::Storage.read?(dir / "missing").should be_nil
    end
  end

  it "reports failures as Storage::Error" do
    with_temp_dir do |dir|
      File.write(dir / "blocker", "file")
      error = expect_raises(Garnet::Storage::Error) { Garnet::Storage.write_atomic(dir / "blocker" / "x", "data") }
      error.should be_a(Garnet::Error)
    end
  end
end

describe Garnet::Storage do
  it "resolves paths inside its root and reads and writes files" do
    with_temp_dir do |dir|
      storage = Garnet::Storage.new("game", root: dir)
      storage.path("a/./b.txt").should eq(dir / "a" / "b.txt")
      expect_raises(Garnet::Storage::Error) { storage.path("../escape") }
      expect_raises(Garnet::Storage::Error) { storage.path("/etc/passwd") }
      storage.exists?("notes.txt").should be_false
      storage.write("notes.txt", "hi")
      storage.read?("notes.txt").should eq("hi")
      storage.delete("notes.txt").should be_true
      storage.read?("notes.txt").should be_nil
    end
  end
end
