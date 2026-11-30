require "spec"
require "../src/garnet-storage"

def with_temp_dir(&)
  dir = Path[Dir.tempdir] / "garnet-storage-spec-#{Random::Secure.hex(6)}"
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir.to_s)
  end
end

require "file_utils"
