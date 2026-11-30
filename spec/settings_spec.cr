require "./spec_helper"

describe Garnet::Settings do
  it "has sensible defaults and clamps writes" do
    settings = Garnet::Settings.new
    settings.display.width.should eq(1280)
    settings.volume("music").should eq(1_f32)
    settings.volume("unknown").should eq(1_f32)
    settings.set_volume("music", 3).should eq(1_f32)
    settings.set_volume("music", -1).should eq(0_f32)
    settings.master_volume = 0.5
    settings.set_volume("sfx", 0.5)
    settings.effective_volume("sfx").should eq(0.25_f32)
    settings.muted = true
    settings.effective_volume("sfx").should eq(0_f32)

    display = settings.display
    display.width = 10
    display.ui_scale = Float32::NAN
    display.max_fps = 5
    settings.display = display
    settings.display.width.should eq(320)
    settings.display.ui_scale.should eq(1_f32)
    settings.display.max_fps.should eq(15)
  end

  it "notifies listeners only for effective changes" do
    settings = Garnet::Settings.new
    sections = [] of Garnet::Settings::Section
    registration = settings.on_change { |section| sections << section }
    settings.set_volume("music", 1)
    settings.set_volume("music", 0.5)
    settings.display = settings.display
    display = settings.display
    display.vsync = false
    settings.display = display
    settings.controls = JSON.parse(%({"jump": "space"}))
    settings.set_custom("difficulty", JSON::Any.new("hard"))
    settings.delete_custom("difficulty")
    settings.delete_custom("difficulty")
    sections.should eq([Garnet::Settings::Section::Audio, Garnet::Settings::Section::Display,
                        Garnet::Settings::Section::Controls, Garnet::Settings::Section::Custom,
                        Garnet::Settings::Section::Custom])
    registration.close
    settings.muted = true
    sections.size.should eq(5)
  end

  it "round-trips JSON and loads leniently with clamping" do
    settings = Garnet::Settings.new
    settings.set_volume("music", 0.25)
    settings.controls = JSON.parse(%({"jump": ["space", "pad.a"]}))
    settings.set_custom("lang", JSON::Any.new("fr"))
    display = settings.display
    display.window_mode = :borderless
    settings.display = display
    copy = Garnet::Settings.from_json(settings.to_json)
    copy.volume("music").should eq(0.25_f32)
    copy.controls["jump"][1].should eq("pad.a")
    copy.custom?("lang").should eq("fr")
    copy.display.window_mode.borderless?.should be_true
    JSON.parse(settings.to_json)["version"].should eq(Garnet::Settings::VERSION)

    loose = Garnet::Settings.from_json(%({"display": {"width": 99999, "height": "tall", "window_mode": "sideways", "ui_scale": 9, "max_fps": 144.4},
      "audio": {"master": 7, "muted": "yes", "buses": {"music": -2, "ambience": 0.3, "bad": "x"}}, "unknown": 1}))
    loose.display.width.should eq(16384)
    loose.display.height.should eq(720)
    loose.display.window_mode.windowed?.should be_true
    loose.display.ui_scale.should eq(4_f32)
    loose.display.max_fps.should eq(144)
    loose.master_volume.should eq(1_f32)
    loose.muted?.should be_false
    loose.volume("music").should eq(0_f32)
    loose.volume("ambience").should eq(0.3_f32)
    Garnet::Settings.from_json("not json").display.width.should eq(1280)
    Garnet::Settings.from_json("[]").master_volume.should eq(1_f32)
  end
end

describe "Garnet::Storage plugin" do
  it "installs storage and settings resources, emits changes and autosaves" do
    with_temp_dir do |dir|
      File.write(dir / "settings.json", %({"audio": {"buses": {"music": 0.5}}}))
      world = Garnet::World.new
      world.add_plugin(Garnet::Storage.new("game", root: dir))
      world.resource(Garnet::Storage).root.should eq(dir)
      settings = world.resource(Garnet::Settings)
      settings.volume("music").should eq(0.5_f32)
      seen = [] of Garnet::Settings::Section
      world.schedule.add(:update, name: "spec.settings") do |w, _|
        w.events(Garnet::SettingsChanged) { |event| seen << event.section }
      end
      settings.set_volume("music", 0.2)
      world.frame(0.016_f32)
      seen.should eq([Garnet::Settings::Section::Audio])
      Garnet::Settings.from_json(File.read(dir / "settings.json")).volume("music").should eq(0.2_f32)
      settings.muted = true
      world.close
      Garnet::Settings.from_json(File.read(dir / "settings.json")).muted?.should be_true
      world.resource?(Garnet::Settings).should be_nil
    end
  end

  it "uses defaults when the settings file is corrupt" do
    with_temp_dir do |dir|
      File.write(dir / "settings.json", "garbage")
      Garnet::Storage.new("game", root: dir).settings.master_volume.should eq(1_f32)
    end
  end

  it "reads and writes typed custom values with clamping and validation" do
    settings = Garnet::Settings.new
    changes = 0
    settings.on_change { changes += 1 }
    settings.custom(Int32, "brightness", default: 100).should eq(100)
    settings.set_custom("brightness", 160, clamp: 70..140).should eq(140)
    settings.custom(Int32, "brightness", default: 100).should eq(140)
    settings.custom(Int32, "brightness", default: 100, clamp: 70..120).should eq(120)
    settings.custom?("brightness").should eq(JSON::Any.new(140_i64))
    settings.set_custom("brightness", 140)
    changes.should eq(1)

    settings.set_custom("shake", false)
    settings.custom(Bool, "shake", default: true).should be_false
    settings.set_custom("gamma", 2.5_f32, clamp: 0.5..2.0).should eq(2.0_f32)
    settings.custom(Float32, "gamma", default: 1_f32).should eq(2_f32)
    settings.set_custom("size", {1920, 1080})
    settings.custom(Tuple(Int32, Int32), "size", default: {0, 0}).should eq({1920, 1080})
    settings.set_custom("name", "Ada")
    settings.custom(String, "name", default: "").should eq("Ada")

    # Wrong types and failed validation fall back to the default.
    settings.custom(Bool, "name", default: true).should be_true
    settings.custom(Int32, "size", default: 7).should eq(7)
    settings.custom(Tuple(Int32, Int32), "name", default: {0, 0}).should eq({0, 0})
    settings.custom(String, "name", default: "en") { |name| name if name.size == 2 }.should eq("en")
    settings.custom(Int32, "brightness", default: 0) { |value| value // 2 }.should eq(70)

    expect_raises(ArgumentError) { settings.set_custom("name", "toolong") { |name| name if name.size < 4 } }
    settings.custom(String, "name", default: "").should eq("Ada")
    settings.set_custom("name", "Bo") { |name| name if name.size < 4 }.should eq("Bo")
    expect_raises(ArgumentError) { settings.set_custom("ratio", Float64::NAN) }
  end

  it "reads custom numbers leniently after a round trip" do
    settings = Garnet::Settings.from_json(%({"custom": {"level": 3.0, "speed": 2, "inf": "x"}}))
    settings.custom(Int32, "level", default: 0).should eq(3)
    settings.custom(Float64, "speed", default: 0.0).should eq(2.0)
    settings.custom(Int64, "speed", default: 0_i64).should eq(2_i64)
    settings.custom(Float64, "inf", default: 1.0).should eq(1.0)
  end

  it "stores volumes as Float32 from 0 to 1" do
    settings = Garnet::Settings.new
    settings.set_volume("music", 0.4).should be_a(Float32)
    settings.master_volume = 80
    settings.master_volume.should eq(1_f32)
    settings.set_volume("music", Float32::NAN).should eq(1_f32)
  end
end
