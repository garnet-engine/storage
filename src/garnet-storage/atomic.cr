module Garnet
  class Storage
    # Writes *content* to *path* so readers see either the old file or the
    # complete new one, even after a crash or power loss.
    #
    # The content goes to a temporary file in the same directory, which is
    # flushed to disk, renamed over *path*, and the directory entry is flushed
    # too (on POSIX systems). Missing parent directories are created.
    def self.write_atomic(path : Path | String, content : String | Bytes) : Nil
      path = Path[path]
      directory = path.parent
      temp = directory / ".#{path.basename}.#{Random::Secure.hex(6)}.tmp"
      begin
        Dir.mkdir_p(directory)
        File.open(temp, "wb") do |file|
          file.write(content.to_slice)
          file.fsync
        end
        File.rename(temp, path)
        sync_directory(directory)
      rescue ex : IO::Error | File::Error
        File.delete?(temp) rescue nil
        raise Error.new("Could not write #{path}: #{ex.message}", cause: ex)
      end
    end

    # Returns the contents of *path*, or `nil` if it does not exist.
    def self.read?(path : Path | String) : String?
      File.read(path)
    rescue File::NotFoundError
      nil
    rescue ex : IO::Error | File::Error
      raise Error.new("Could not read #{path}: #{ex.message}", cause: ex)
    end

    private def self.sync_directory(directory : Path) : Nil
      {% unless flag?(:win32) %}
        descriptor = LibC.open(directory.to_s, LibC::O_RDONLY)
        if descriptor >= 0
          LibC.fsync(descriptor)
          LibC.close(descriptor)
        end
      {% end %}
    end
  end
end
