module Garnet
  class Storage
    # Reports a storage path, read, write or format problem.
    class Error < Garnet::Error
    end

    # Operating system families with distinct user data conventions.
    enum Platform
      MacOS
      IOS
      Linux
      Windows

      # The platform this program was compiled for.
      def self.current : Platform
        {% if flag?(:ios) %}
          IOS
        {% elsif flag?(:darwin) %}
          MacOS
        {% elsif flag?(:win32) %}
          Windows
        {% else %}
          Linux
        {% end %}
      end
    end

    # Locates per-user directories following each platform's conventions.
    #
    # | Platform | `data` (saves, settings)                      | `cache`                        |
    # |----------|-----------------------------------------------|--------------------------------|
    # | macOS    | `~/Library/Application Support/<app>`         | `~/Library/Caches/<app>`       |
    # | iOS      | `<sandbox>/Library/Application Support/<app>` | `<sandbox>/Library/Caches/<app>` |
    # | Linux    | `$XDG_DATA_HOME/<app>` (`~/.local/share`)     | `$XDG_CACHE_HOME/<app>` (`~/.cache`) |
    # | Windows  | `%APPDATA%\<organization>\<app>`              | `%LOCALAPPDATA%\<organization>\<app>\Cache` |
    #
    # *app* is the directory name, for example `"com.example.mygame"` or
    # `"My Game"`. *organization* is only used on Windows, where it is
    # conventional. *env* defaults to the process environment and can be
    # replaced in tests.
    module Paths
      # Returns the directory for durable per-user data such as saves and settings.
      def self.data(app : String, *, organization : String? = nil, platform : Platform = Platform.current,
                    env : Hash(String, String) | ENV.class = ENV) : Path
        validate(app)
        organization.try { |name| validate(name) }
        case platform
        in .mac_os?, .ios?
          home(env) / "Library" / "Application Support" / app
        in .linux?
          xdg(env, "XDG_DATA_HOME", ".local/share") / app
        in .windows?
          windows(env, "APPDATA", organization, app)
        end
      end

      # Returns the directory for disposable caches.
      def self.cache(app : String, *, organization : String? = nil, platform : Platform = Platform.current,
                     env : Hash(String, String) | ENV.class = ENV) : Path
        validate(app)
        organization.try { |name| validate(name) }
        case platform
        in .mac_os?, .ios?
          home(env) / "Library" / "Caches" / app
        in .linux?
          xdg(env, "XDG_CACHE_HOME", ".cache") / app
        in .windows?
          windows(env, "LOCALAPPDATA", organization, app) / "Cache"
        end
      end

      # Raises `Storage::Error` unless *name* is a single, non-hidden path segment.
      def self.validate(name : String) : String
        if name.empty? || name.starts_with?('.') || name.includes?('/') || name.includes?('\\') || name.includes?('\0') || name.includes?(':')
          raise Error.new("#{name.inspect} is not a valid directory or file name")
        end
        name
      end

      private def self.home(env) : Path
        home = env["HOME"]?
        raise Error.new("HOME is not set") if home.nil? || home.empty?
        Path.posix(home)
      end

      private def self.xdg(env, variable : String, fallback : String) : Path
        if (value = env[variable]?) && value.starts_with?('/')
          Path.posix(value)
        else
          home(env).join(fallback)
        end
      end

      private def self.windows(env, variable : String, organization : String?, app : String) : Path
        base = env[variable]?
        base = env["USERPROFILE"]?.try { |profile| "#{profile}\\AppData\\#{variable == "APPDATA" ? "Roaming" : "Local"}" } if base.nil? || base.empty?
        raise Error.new("#{variable} is not set") if base.nil? || base.empty?
        path = Path.windows(base)
        path = path / organization if organization
        path / app
      end
    end
  end
end
