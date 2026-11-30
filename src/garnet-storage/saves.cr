module Garnet
  class Storage
    # Describes a save slot on disk without loading its data.
    record SlotInfo, name : String, version : Int32, saved_at : Time?, path : Path

    # Versioned JSON save slots for a serializable type *T*.
    #
    # Each slot is one atomically written file,
    # `{"version": 3, "saved_at": "...", "data": {...}}`. Loading an older
    # version runs the registered migrations in order, each upgrading the raw
    # JSON by one version, before deserializing.
    #
    # ```
    # class Progress
    #   include JSON::Serializable
    #   property level = 1
    #   property coins = 0
    #   def initialize; end
    # end
    #
    # saves = storage.saves(Progress, version: 2)
    # saves.migrate(1) { |data| data.as_h["coins"] = JSON::Any.new(0_i64); data }
    # saves.save("slot1", progress)
    # progress = saves.load?("slot1") || Progress.new
    # ```
    #
    # *T* needs `to_json` and `T.from_json`, which `JSON::Serializable`
    # provides. Loading raises `Storage::Error` for corrupt files, versions
    # newer than *version*, or missing migrations.
    class Saves(T)
      EXTENSION = ".json"

      # Current format version written by `#save`.
      getter version : Int32
      # Directory holding the slot files.
      getter directory : Path

      @migrations = {} of Int32 => Proc(JSON::Any, JSON::Any)

      def initialize(@directory : Path, @version : Int32)
        raise ArgumentError.new("Save version must be positive") if @version < 1
      end

      # Registers how to upgrade data saved as version *from* to version `from + 1`.
      # The block receives the slot's `data` and returns the upgraded value.
      def migrate(from : Int32, &block : JSON::Any -> JSON::Any) : self
        unless 1 <= from < @version
          raise ArgumentError.new("Migrations must start from a version between 1 and #{@version - 1}")
        end
        @migrations[from] = block
        self
      end

      # Writes *data* to *slot* atomically.
      def save(slot : String, data : T) : Nil
        document = JSON.build do |json|
          json.object do
            json.field "version", @version
            json.field "saved_at", Time.utc.to_rfc3339
            json.field "data" { data.to_json(json) }
          end
        end
        Storage.write_atomic(path(slot), document)
      end

      # Loads *slot*, migrating old versions. Returns `nil` if it does not exist.
      def load?(slot : String) : T?
        text = Storage.read?(path(slot)) || return nil
        version, data = parse(slot, text)
        while version < @version
          migration = @migrations[version]? || raise Error.new("Save #{slot.inspect} is version #{version}; no migration to #{version + 1}")
          data = migration.call(data)
          version += 1
        end
        begin
          T.from_json(data.to_json)
        rescue ex : JSON::Error | TypeCastError | KeyError
          raise Error.new("Save #{slot.inspect} does not match #{T}: #{ex.message}", cause: ex)
        end
      end

      # Loads *slot*, raising `Storage::Error` if it does not exist.
      def load(slot : String) : T
        load?(slot) || raise Error.new("Save #{slot.inspect} does not exist")
      end

      # Reports whether *slot* exists.
      def exists?(slot : String) : Bool
        File.exists?(path(slot))
      end

      # Deletes *slot*. Returns whether it existed.
      def delete(slot : String) : Bool
        File.delete?(path(slot))
      end

      # Lists slots, most recently saved first. Unreadable files are skipped.
      def slots : Array(SlotInfo)
        return [] of SlotInfo unless Dir.exists?(@directory)
        result = [] of SlotInfo
        Dir.each_child(@directory) do |file|
          next unless file.ends_with?(EXTENSION) && !file.starts_with?('.')
          name = file.rchop(EXTENSION)
          begin
            text = Storage.read?(@directory / file) || next
            version, _ = parse(name, text)
            saved_at = JSON.parse(text).as_h?.try(&.["saved_at"]?).try(&.as_s?).try { |value| Time.parse_rfc3339(value) rescue nil }
            result << SlotInfo.new(name, version, saved_at, @directory / file)
          rescue Error
          end
        end
        result.sort_by! { |info| info.saved_at || Time::UNIX_EPOCH }.reverse!
      end

      # Returns the file path for *slot*. Slot names are single file names.
      def path(slot : String) : Path
        Paths.validate(slot)
        @directory / "#{slot}#{EXTENSION}"
      end

      private def parse(slot : String, text : String) : {Int32, JSON::Any}
        document = JSON.parse(text).as_h? || raise Error.new("Save #{slot.inspect} is not a JSON object")
        version = document["version"]?.try(&.as_i64?) || raise Error.new("Save #{slot.inspect} has no version")
        data = document["data"]? || raise Error.new("Save #{slot.inspect} has no data")
        if version > @version
          raise Error.new("Save #{slot.inspect} is version #{version}, newer than #{@version}")
        elsif version < 1
          raise Error.new("Save #{slot.inspect} has invalid version #{version}")
        end
        {version.to_i32, data}
      rescue ex : JSON::ParseException
        raise Error.new("Save #{slot.inspect} is not valid JSON: #{ex.message}", cause: ex)
      end
    end
  end
end
