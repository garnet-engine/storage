require "./spec_helper"

module SavesSpec
  class Progress
    include JSON::Serializable

    property level : Int32
    property coins : Int32
    property name : String

    def initialize(@level = 1, @coins = 0, @name = "hero")
    end
  end
end

describe Garnet::Storage::Saves do
  it "saves and loads slots atomically with a version header" do
    with_temp_dir do |dir|
      saves = Garnet::Storage.new("game", root: dir).saves(SavesSpec::Progress, version: 1)
      saves.load?("slot1").should be_nil
      saves.save("slot1", SavesSpec::Progress.new(level: 3, coins: 9))
      saves.exists?("slot1").should be_true
      loaded = saves.load("slot1")
      {loaded.level, loaded.coins}.should eq({3, 9})
      document = JSON.parse(File.read(dir / "saves" / "slot1.json"))
      document["version"].should eq(1)
      document["saved_at"].as_s.should_not be_empty
      saves.slots.map(&.name).should eq(["slot1"])
      saves.delete("slot1").should be_true
      expect_raises(Garnet::Storage::Error, /does not exist/) { saves.load("slot1") }
      expect_raises(Garnet::Storage::Error) { saves.save("../evil", SavesSpec::Progress.new) }
    end
  end

  it "migrates older versions step by step" do
    with_temp_dir do |dir|
      Dir.mkdir_p(dir / "saves")
      File.write(dir / "saves" / "old.json", %({"version": 1, "data": {"lvl": 4}}))
      saves = Garnet::Storage::Saves(SavesSpec::Progress).new(dir / "saves", 3)
      saves.migrate(1) do |data|
        hash = data.as_h
        JSON::Any.new({"level" => hash["lvl"], "name" => JSON::Any.new("hero")})
      end
      expect_raises(Garnet::Storage::Error, /no migration to 3/) { saves.load("old") }
      saves.migrate(2) { |data| data.as_h["coins"] = JSON::Any.new(100_i64); data }
      progress = saves.load("old")
      {progress.level, progress.coins, progress.name}.should eq({4, 100, "hero"})
      saves.slots.first.version.should eq(1)
      expect_raises(ArgumentError) { saves.migrate(3) { |data| data } }
    end
  end

  it "rejects corrupt, future and mismatched saves" do
    with_temp_dir do |dir|
      Dir.mkdir_p(dir / "saves")
      saves = Garnet::Storage::Saves(SavesSpec::Progress).new(dir / "saves", 2)
      File.write(dir / "saves" / "bad.json", "{nope")
      File.write(dir / "saves" / "array.json", "[1]")
      File.write(dir / "saves" / "future.json", %({"version": 9, "data": {}}))
      File.write(dir / "saves" / "shape.json", %({"version": 2, "data": {"level": "high"}}))
      expect_raises(Garnet::Storage::Error, /not valid JSON/) { saves.load("bad") }
      expect_raises(Garnet::Storage::Error, /not a JSON object/) { saves.load("array") }
      expect_raises(Garnet::Storage::Error, /newer/) { saves.load("future") }
      expect_raises(Garnet::Storage::Error, /does not match/) { saves.load("shape") }
      saves.slots.map(&.name).should eq(["shape"])
    end
  end
end
