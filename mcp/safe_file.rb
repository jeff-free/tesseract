# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'pathname'
require 'time'

module Tesseract
  # Every write to a file the user may own goes through here: back up first, replace atomically,
  # and give up if somebody else changed the file after it was read.
  module SafeFile
    class ConflictError < StandardError; end

    BACKUPS_PER_FILE = 20

    module_function

    def state_dir
      Pathname.new(File.expand_path('~/.tesseract'))
    end

    # Returns nil when the file does not exist; raises when it cannot be read as UTF-8 text.
    def read(path)
      return nil unless File.exist?(path)

      text = File.binread(path).force_encoding(Encoding::UTF_8)
      raise ConflictError, "#{path} 不是有效的 UTF-8 檔案，未修改" unless text.valid_encoding?

      text
    end

    # `expected` is the content the caller based `content` on (nil = the file did not exist).
    # A symlinked file is updated where it really lives, so the user's link survives.
    # Returns the backup path, or nil when there was nothing to back up.
    def write(path, content, expected:)
      raise ConflictError, "#{path} 是失效的連結，未修改" if File.symlink?(path) && !File.exist?(path)

      real = File.exist?(path) ? File.realpath(path) : path.to_s
      raise ConflictError, "#{path} 不是一般檔案，未修改" if File.exist?(real) && !File.file?(real)

      FileUtils.mkdir_p(File.dirname(real))
      temp = "#{real}.tesseract-#{Process.pid}.tmp"
      mode = File.exist?(real) ? File.stat(real).mode & 0o777 : nil
      File.open(temp, File::WRONLY | File::CREAT | File::EXCL, mode || 0o644) do |file|
        file.binmode
        file.write(content)
      end
      File.chmod(mode, temp) if mode

      saved = backup(real)
      raise ConflictError, "#{path} 剛被其他程式修改，未寫入，請再試一次" unless read(real) == expected

      File.rename(temp, real)
      saved
    ensure
      FileUtils.rm_f(temp) if temp
    end

    def backup(path)
      return nil unless File.file?(path)

      # Backups can contain credentials (e.g. ~/.claude.json), so only the user may read them.
      dir = state_dir.join('backups')
      FileUtils.mkdir_p(dir, mode: 0o700)
      prefix = "#{Digest::SHA256.hexdigest(path.to_s)[0, 10]}-#{File.basename(path)}"
      target = dir.join("#{prefix}.#{Time.now.strftime('%Y%m%d%H%M%S%6N')}")
      File.open(target, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
        file.binmode
        file.write(File.binread(path))
      end
      old = dir.children.select { |child| child.basename.to_s.start_with?("#{prefix}.") }.sort
      old[0...-BACKUPS_PER_FILE].each(&:unlink) if old.size > BACKUPS_PER_FILE
      target.to_s
    end

    # Several AI tools may each start an MCP server at the same moment.
    def with_lock
      FileUtils.mkdir_p(state_dir, mode: 0o700)
      File.open(state_dir.join('lock'), File::RDWR | File::CREAT, 0o600) do |file|
        file.flock(File::LOCK_EX)
        yield
      end
    end
  end
end
