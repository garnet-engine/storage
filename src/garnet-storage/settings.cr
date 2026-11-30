module Garnet
  # Emitted when a section of the `Settings` resource changes.
  record SettingsChanged, section : Settings::Section

  # Player preferences: display, audio volumes per bus, input bindings and
  # game-specific values.
  #
  # Every write validates or clamps its value and notifies `#on_change`
  # listeners when something actually changed. `Storage` installs this as a
  # world resource, emits `SettingsChanged` events, and saves it after
  # changes. Loading is lenient: unknown keys are ignored and invalid or
  # out-of-range values fall back to defaults or the nearest valid value, so a
  # hand-edited or outdated file never prevents the game from starting.
  #
  # ```
  # settings = world.resource(Garnet::Settings)
  # settings.set_volume("music", 0.4)
  # display = settings.display
  # display.vsync = false
  # settings.display = display
  # mixer.gain = settings.effective_volume("music")
  # ```
  class Settings
    # Version written to the settings file.
    VERSION = 1

    # The part of the settings a change affected.
    enum Section
      Display
      Audio
      Controls
      Custom
    end

    enum WindowMode
      Windowed
      Fullscreen
      Borderless
    end

    # Display preferences. Assign a modified copy with `Settings#display=`.
    struct Display
      MIN_WIDTH    =   320
      MIN_HEIGHT   =   240
      MAX_EXTENT   = 16384
      MIN_UI_SCALE = 0.5_f32
      MAX_UI_SCALE = 4.0_f32
      MAX_FPS      =  1000

      property window_mode : WindowMode = WindowMode::Windowed
      # Window width and height in logical pixels, for windowed mode.
      property width : Int32 = 1280
      property height : Int32 = 720
      property vsync : Bool = true
      # Frame rate cap; 0 means uncapped. Otherwise clamped to 15..1000.
      property max_fps : Int32 = 0
      # User interface scale, clamped to 0.5..4.
      property ui_scale : Float32 = 1_f32
      # Preferred monitor index.
      property monitor : Int32 = 0

      def initialize
      end

      # Returns a copy with every field clamped into its valid range.
      def validated : Display
        copy = self
        copy.width = width.clamp(MIN_WIDTH, MAX_EXTENT)
        copy.height = height.clamp(MIN_HEIGHT, MAX_EXTENT)
        copy.max_fps = max_fps <= 0 ? 0 : max_fps.clamp(15, MAX_FPS)
        copy.ui_scale = ui_scale.finite? ? ui_scale.clamp(MIN_UI_SCALE, MAX_UI_SCALE) : 1_f32
        copy.monitor = {monitor, 0}.max
        copy
      end

      # :nodoc:
      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "window_mode", window_mode.to_s.underscore
          json.field "width", width
          json.field "height", height
          json.field "vsync", vsync
          json.field "max_fps", max_fps
          json.field "ui_scale", ui_scale
          json.field "monitor", monitor
        end
      end

      # :nodoc:
      def self.parse(any : JSON::Any?) : Display
        display = Display.new
        hash = any.try(&.as_h?) || return display
        hash["window_mode"]?.try(&.as_s?).try { |name| WindowMode.parse?(name) }.try { |mode| display.window_mode = mode }
        Settings.int(hash["width"]?).try { |value| display.width = value }
        Settings.int(hash["height"]?).try { |value| display.height = value }
        hash["vsync"]?.try(&.as_bool?).try { |value| display.vsync = value }
        Settings.int(hash["max_fps"]?).try { |value| display.max_fps = value }
        Settings.float(hash["ui_scale"]?).try { |value| display.ui_scale = value.to_f32 }
        Settings.int(hash["monitor"]?).try { |value| display.monitor = value }
        display.validated
      end
    end

    # Default audio buses. Any bus name is accepted; unknown buses default to 1.
    DEFAULT_BUSES = {"music" => 1_f32, "sfx" => 1_f32, "voice" => 1_f32, "ui" => 1_f32}

    @display = Display.new
    @master_volume = 1_f32
    @muted = false
    @buses : Hash(String, Float32) = DEFAULT_BUSES.dup
    @controls = JSON::Any.new(nil)
    @custom = {} of String => JSON::Any
    @listeners = [] of {Schedule::Registration, Proc(Section, Nil)}

    def initialize
    end

    # Parses settings JSON leniently. Malformed JSON yields defaults.
    def self.from_json(text : String) : Settings
      any = JSON.parse(text) rescue nil
      from_json_any(any)
    end

    # :nodoc:
    def self.from_json_any(any : JSON::Any?) : Settings
      settings = Settings.new
      if hash = any.try(&.as_h?)
        settings.load(hash)
      end
      settings
    end

    protected def load(hash : Hash(String, JSON::Any)) : Nil
      @display = Display.parse(hash["display"]?)
      if audio = hash["audio"]?.try(&.as_h?)
        Settings.float(audio["master"]?).try { |value| @master_volume = Settings.clamp_volume(value) }
        audio["muted"]?.try(&.as_bool?).try { |value| @muted = value }
        audio["buses"]?.try(&.as_h?).try &.each do |name, value|
          next if name.empty?
          Settings.float(value).try { |volume| @buses[name] = Settings.clamp_volume(volume) }
        end
      end
      @controls = hash["controls"]? || JSON::Any.new(nil)
      hash["custom"]?.try(&.as_h?).try { |custom| @custom = custom.dup }
    end

    # Serializes the settings, including a `version` field.
    def to_json(json : JSON::Builder) : Nil
      json.object do
        json.field "version", VERSION
        json.field "display" { @display.to_json(json) }
        json.field "audio" do
          json.object do
            json.field "master", @master_volume
            json.field "muted", @muted
            json.field "buses" { @buses.to_json(json) }
          end
        end
        json.field "controls" { @controls.to_json(json) }
        json.field "custom" { @custom.to_json(json) }
      end
    end

    # :ditto:
    def to_json : String
      JSON.build(indent: "  ") { |json| to_json(json) }
    end

    # Calls *block* after each effective change. Close the registration to stop.
    def on_change(&block : Section ->) : Schedule::Registration
      registration = Schedule::Registration.new { |closed| @listeners.reject! { |entry| entry[0].same?(closed) } }
      @listeners << {registration, block}
      registration
    end

    # ---------------------------------------------------------------------
    # Display

    # Returns a copy of the display preferences.
    def display : Display
      @display
    end

    # Replaces the display preferences, clamped by `Display#validated`.
    def display=(value : Display) : Display
      value = value.validated
      unless value == @display
        @display = value
        changed(Section::Display)
      end
      value
    end

    # ---------------------------------------------------------------------
    # Audio

    # Master volume from 0 to 1.
    def master_volume : Float32
      @master_volume
    end

    # Sets the master volume, clamped to 0..1.
    def master_volume=(value : Number) : Float32
      volume = Settings.clamp_volume(value)
      unless volume == @master_volume
        @master_volume = volume
        changed(Section::Audio)
      end
      volume
    end

    def muted? : Bool
      @muted
    end

    def muted=(value : Bool) : Bool
      unless value == @muted
        @muted = value
        changed(Section::Audio)
      end
      value
    end

    # Volume of *bus* from 0 to 1; buses never set default to 1.
    def volume(bus : String) : Float32
      @buses[bus]? || 1_f32
    end

    # Sets the volume of *bus*, clamped to 0..1.
    def set_volume(bus : String, value : Number) : Float32
      raise ArgumentError.new("Bus name must not be empty") if bus.empty?
      volume = Settings.clamp_volume(value)
      unless @buses[bus]? == volume
        @buses[bus] = volume
        changed(Section::Audio)
      end
      volume
    end

    # Volume to apply to *bus*: zero when muted, else master × bus.
    def effective_volume(bus : String) : Float32
      @muted ? 0_f32 : @master_volume * volume(bus)
    end

    # Returns a copy of the per-bus volumes.
    def buses : Hash(String, Float32)
      @buses.dup
    end

    # ---------------------------------------------------------------------
    # Controls and custom values

    # Input bindings as an opaque JSON value owned by the input system.
    def controls : JSON::Any
      @controls
    end

    # Replaces the input bindings.
    def controls=(value : JSON::Any) : JSON::Any
      unless value == @controls
        @controls = value
        changed(Section::Controls)
      end
      value
    end

    # Returns the game-specific value stored under *key*, or `nil`.
    def custom?(key : String) : JSON::Any?
      @custom[key]?
    end

    # Stores a game-specific value under *key*.
    def set_custom(key : String, value : JSON::Any) : JSON::Any
      unless @custom[key]? == value
        @custom[key] = value
        changed(Section::Custom)
      end
      value
    end

    # Returns the custom value under *key* as *type*, or *default* when it is
    # missing, has another type or fails validation.
    #
    # *type* may be `Bool`, `String`, `Int32`, `Int64`, `Float32`, `Float64`
    # or any type with `from_json` (tuples, arrays, `JSON::Serializable`).
    # Numbers convert leniently (`2.0` reads as `Int32` 2) and non-finite
    # floats are rejected. With *clamp* the value is clamped into the range.
    #
    # ```
    # brightness = settings.custom(Int32, "brightness", default: 100, clamp: 70..140)
    # size = settings.custom(Tuple(Int32, Int32), "fullscreen_size", default: {0, 0})
    # ```
    def custom(type : T.class, key : String, *, default : T, clamp : Range? = nil) : T forall T
      value = @custom[key]?.try { |any| Settings.decode(any, T) }
      return default if value.nil?
      clamp ? Settings.clamp(value, clamp) : value
    end

    # Like `#custom` with a validation hook: the block returns the value to use
    # (possibly corrected) or `nil` to fall back to *default*.
    #
    # ```
    # language = settings.custom(String, "language", default: "en") { |code| code if LANGUAGES.includes?(code) }
    # ```
    def custom(type : T.class, key : String, *, default : T, & : T -> T?) : T forall T
      value = @custom[key]?.try { |any| Settings.decode(any, T) }
      return default if value.nil?
      validated = yield value
      validated.nil? ? default : validated
    end

    # Stores *value* under *key*, clamped into *clamp* when given, and returns
    # what was stored. Accepts the same types as `#custom`.
    #
    # ```
    # settings.set_custom("brightness", 160, clamp: 70..140) # => 140
    # settings.set_custom("shake", false)
    # ```
    def set_custom(key : String, value : T, *, clamp : Range? = nil) : T forall T
      {% if T == JSON::Any %}
        {% raise "Use set_custom(key, value : JSON::Any) without clamp:" %}
      {% end %}
      value = Settings.clamp(value, clamp) if clamp
      Settings.check_finite(value)
      set_custom(key, JSON.parse(value.to_json))
      value
    end

    # Validates *value* with the block before storing it. The block returns
    # the value to store (possibly corrected) or `nil` to reject it, which
    # raises `ArgumentError` and leaves the setting unchanged.
    def set_custom(key : String, value : T, & : T -> T?) : T forall T
      validated = yield value
      raise ArgumentError.new("Invalid value for custom setting #{key.inspect}: #{value.inspect}") if validated.nil?
      set_custom(key, validated)
    end

    # Removes the game-specific value under *key*.
    def delete_custom(key : String) : Nil
      changed(Section::Custom) if @custom.delete(key)
    end

    private def changed(section : Section) : Nil
      @listeners.dup.each { |(registration, block)| block.call(section) unless registration.closed? }
    end

    # :nodoc:
    def self.decode(any : JSON::Any, type : T.class) : T? forall T
      {% if T == Bool %}
        any.as_bool?
      {% elsif T == String %}
        any.as_s?
      {% elsif T == Int32 %}
        int(any)
      {% elsif T == Int64 %}
        any.as_i64? || float(any).try { |value| value.round.to_i64 if value.finite? && Int64::MIN <= value <= Int64::MAX }
      {% elsif T == Float64 %}
        float(any).try { |value| value if value.finite? }
      {% elsif T == Float32 %}
        float(any).try { |value| value.to_f32 if value.finite? && value.abs <= Float32::MAX }
      {% else %}
        begin
          T.from_json(any.to_json)
        rescue JSON::ParseException | TypeCastError | ArgumentError
          nil
        end
      {% end %}
    end

    # :nodoc:
    def self.clamp(value : T, range : Range) : T forall T
      clamped = value.clamp(range)
      {% if T < Number %}
        clamped.is_a?(T) ? clamped : T.new(clamped)
      {% else %}
        clamped.as(T)
      {% end %}
    end

    # :nodoc:
    def self.check_finite(value) : Nil
      if value.is_a?(Float) && !value.finite?
        raise ArgumentError.new("Custom setting values must be finite")
      end
    end

    # :nodoc:
    def self.clamp_volume(value : Number) : Float32
      volume = value.to_f32
      volume.finite? ? volume.clamp(0_f32, 1_f32) : 1_f32
    end

    # :nodoc:
    def self.int(any : JSON::Any?) : Int32?
      if value = any.try(&.as_i64?)
        value.clamp(Int32::MIN.to_i64, Int32::MAX.to_i64).to_i32
      elsif value = any.try(&.as_f?)
        value.finite? ? value.clamp(Int32::MIN.to_f64, Int32::MAX.to_f64).round.to_i32 : nil
      end
    end

    # :nodoc:
    def self.float(any : JSON::Any?) : Float64?
      any.try(&.as_f?) || any.try(&.as_i64?).try(&.to_f64)
    end
  end
end
