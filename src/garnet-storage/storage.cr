module Garnet
  # Per-user file storage for a game, usable on its own or as a world plugin.
  #
  # ```
  # storage = Garnet::Storage.new("com.example.mygame")
  # storage.root # => ~/Library/Application Support/com.example.mygame on macOS
  # storage.write("replay.bin", bytes)
  # saves = storage.saves(Progress, version: 2)
  #
  # world.add_plugin(Garnet::Storage.new("com.example.mygame"))
  # world.resource(Garnet::Settings).set_volume("music", 0.5)
  # ```
  #
  # As a plugin it adds itself and a `Settings` resource (loaded from
  # `settings.json`) to the world. Settings changes emit `SettingsChanged`
  # and are saved by the `storage.settings` system at the end of the frame
  # (`PostUpdate`), and again when the world closes.
  class Storage
    include Plugin

    # Directory holding everything this storage writes.
    getter root : Path
    # File name of the settings file inside `#root`.
    getter settings_file : String
    # Whether the plugin saves settings after changes.
    getter? autosave : Bool

    @settings : Settings? = nil
    @dirty = false

    # Stores files under the platform data directory for *app* (see `Paths`),
    # or under *root* when given (for tests, portable installs and consoles).
    def initialize(app : String, *, organization : String? = nil, root : Path | String | Nil = nil,
                   @settings_file : String = "settings.json", @autosave : Bool = true)
      @root = root ? Path[root] : Paths.data(app, organization: organization)
      Paths.validate(@settings_file)
    end

    # Resolves *parts* inside `#root`. Raises `Error` for absolute paths or
    # segments that escape the root.
    def path(*parts : String) : Path
      result = @root
      parts.each do |part|
        relative = Path[part]
        if part.empty? || relative.absolute? || relative.anchor
          raise Error.new("#{part.inspect} is not a relative path inside the storage root")
        end
        relative.each_part do |segment|
          raise Error.new("#{part.inspect} escapes the storage root") if segment == ".."
          result = result / segment unless segment == "."
        end
      end
      result
    end

    # Atomically writes *content* to *name* inside `#root`.
    def write(name : String, content : String | Bytes) : Nil
      Storage.write_atomic(path(name), content)
    end

    # Reads *name* inside `#root`, or returns `nil` if it does not exist.
    def read?(name : String) : String?
      Storage.read?(path(name))
    end

    # Reports whether *name* exists inside `#root`.
    def exists?(name : String) : Bool
      File.exists?(path(name))
    end

    # Deletes *name* inside `#root`. Returns whether it existed.
    def delete(name : String) : Bool
      File.delete?(path(name))
    end

    # Returns versioned save slots for *type* stored in *directory*.
    def saves(type : T.class, *, version : Int32, directory : String = "saves") : Saves(T) forall T
      Saves(T).new(path(directory), version)
    end

    # Returns the settings, loading them from `#settings_file` on first use.
    def settings : Settings
      @settings ||= load_settings
    end

    # Reads `#settings_file`, or returns defaults when missing or unreadable.
    def load_settings : Settings
      text = read?(@settings_file) rescue nil
      text ? Settings.from_json(text) : Settings.new
    end

    # Atomically writes the settings to `#settings_file`.
    def save_settings(settings : Settings = self.settings) : Nil
      write(@settings_file, settings.to_json)
      @dirty = false
    end

    def build(world : World) : Nil
      world.add_resource(self)
      settings = world.add_resource(self.settings)
      listener = settings.on_change do |section|
        @dirty = true
        world.emit(SettingsChanged.new(section))
      end
      world.track_registration(listener)
      world.schedule.add(:post_update, 1000, name: "storage.settings") do |_w, _|
        save_settings(settings) if @dirty && @autosave
      end
    end

    def close(world : World) : Nil
      save_settings if @dirty && @autosave
      world.remove_resource(Settings)
      world.remove_resource(Storage)
    end
  end
end
