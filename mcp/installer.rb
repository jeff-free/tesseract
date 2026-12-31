# frozen_string_literal: true

require 'json'
require 'pathname'
require 'fileutils'
require_relative 'safe_file'

module Tesseract
  class MCPInstaller
    attr_reader :mcp_bin

    def initialize(mcp_bin = nil)
      @mcp_bin = mcp_bin || File.expand_path('../bin/tesseract-mcp', __dir__)
    end

    # Auto-detects and installs MCP config into all found AI tool configuration files
    def install_all(_store = nil)
      [
        install_claude_code,
        install_antigravity,
        install_gemini_cli,
        install_claude_desktop,
        install_cursor
      ].compact
    end

    # Installs and symlinks Tesseract skills from iCloud Vault into AI agents
    def install_skills(store)
      return [] unless store

      store.ensure_default_skills!
      results = []

      # 1. Google Antigravity (~/.gemini/config/skills/)
      if antigravity_detected?
        skills_dir = Pathname.new(File.expand_path('~/.gemini/config/skills'))
        results.concat(link_skills_into(store: store, skills_dir: skills_dir, target_name: 'Google Antigravity'))
      end

      # 2. Gemini CLI (~/.gemini/skills/)
      if gemini_cli_detected?
        skills_dir = Pathname.new(File.expand_path('~/.gemini/skills'))
        results.concat(link_skills_into(store: store, skills_dir: skills_dir, target_name: 'Gemini CLI'))
      end

      # 3. Claude Code (~/.claude/skills/)
      claude_root = Pathname.new(File.expand_path('~/.claude'))
      if claude_root.exist?
        skills_dir = claude_root.join('skills')
        results.concat(link_skills_into(store: store, skills_dir: skills_dir, target_name: 'Claude Code'))
      end

      results
    end

    # Checks registration status across all AI tools
    def check_status
      [
        check_claude_code,
        check_antigravity,
        check_gemini_cli,
        check_claude_desktop,
        check_cursor
      ].compact
    end

    def check_claude_code
      path = Pathname.new(File.expand_path('~/.claude.json'))
      claude_dir = Pathname.new(File.expand_path('~/.claude'))
      unless path.file? || claude_dir.directory?
        return { name: 'Claude Code', path: path.to_s, installed: false, detected: false }
      end

      inspect_mcp_config(name: 'Claude Code', path: path)
    end

    def check_antigravity
      primary_path = Pathname.new(File.expand_path('~/.gemini/config/mcp_config.json'))
      legacy_path = Pathname.new(File.expand_path('~/.gemini/antigravity-ide/mcp_config.json'))

      unless antigravity_detected?
        return { name: 'Google Antigravity', path: primary_path.to_s, installed: false, detected: false }
      end

      target = primary_path.file? || !legacy_path.file? ? primary_path : legacy_path
      inspect_mcp_config(name: 'Google Antigravity', path: target)
    end

    def check_gemini_cli
      path = Pathname.new(File.expand_path('~/.gemini/settings.json'))
      unless gemini_cli_detected?
        return { name: 'Gemini CLI', path: path.to_s, installed: false, detected: false }
      end

      inspect_mcp_config(name: 'Gemini CLI', path: path)
    end

    def check_claude_desktop
      dir = Pathname.new(File.expand_path('~/Library/Application Support/Claude'))
      path = dir.join('claude_desktop_config.json')
      return { name: 'Claude Desktop', path: path.to_s, installed: false, detected: false } unless dir.directory?

      inspect_mcp_config(name: 'Claude Desktop', path: path)
    end

    def check_cursor
      dir = Pathname.new(File.expand_path('~/.cursor'))
      path = dir.join('mcp.json')
      return { name: 'Cursor', path: path.to_s, installed: false, detected: false } unless dir.directory?

      inspect_mcp_config(name: 'Cursor', path: path)
    end

    def install_claude_code
      path = Pathname.new(File.expand_path('~/.claude.json'))
      claude_dir = Pathname.new(File.expand_path('~/.claude'))
      return nil unless path.file? || claude_dir.directory?

      write_mcp_server(name: 'Claude Code', path: path)
    end

    def install_antigravity
      return nil unless antigravity_detected?

      primary_path = Pathname.new(File.expand_path('~/.gemini/config/mcp_config.json'))
      result = write_mcp_server(name: 'Google Antigravity', path: primary_path)

      # Keep existing legacy Antigravity IDE config in sync if present as a separate file
      legacy_path = Pathname.new(File.expand_path('~/.gemini/antigravity-ide/mcp_config.json'))
      if legacy_path.file? && !legacy_path.symlink?
        write_mcp_server(name: 'Google Antigravity (Legacy IDE)', path: legacy_path)
      end

      result
    end

    def install_gemini_cli
      return nil unless gemini_cli_detected?

      path = Pathname.new(File.expand_path('~/.gemini/settings.json'))
      write_mcp_server(name: 'Gemini CLI', path: path) { |data| ensure_gemini_context_filenames!(data: data) }
    end

    def install_claude_desktop
      dir = Pathname.new(File.expand_path('~/Library/Application Support/Claude'))
      return nil unless dir.directory?

      write_mcp_server(name: 'Claude Desktop', path: dir.join('claude_desktop_config.json'))
    end

    def install_cursor
      dir = Pathname.new(File.expand_path('~/.cursor'))
      return nil unless dir.directory?

      write_mcp_server(name: 'Cursor', path: dir.join('mcp.json'))
    end

    private

    def antigravity_detected?
      File.directory?(File.expand_path('~/.gemini/config')) ||
        File.directory?(File.expand_path('~/.gemini/antigravity')) ||
        File.directory?(File.expand_path('~/.gemini/antigravity-cli')) ||
        File.directory?(File.expand_path('~/.gemini/antigravity-ide')) ||
        File.exist?(File.expand_path('~/.gemini'))
    end

    def gemini_cli_detected?
      File.file?(File.expand_path('~/.gemini/settings.json')) || command_available?('gemini')
    end

    def command_available?(cmd)
      ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |dir|
        next false if dir.empty?

        candidate = File.join(dir, cmd)
        File.file?(candidate) && File.executable?(candidate)
      end
    end

    def link_skills_into(store:, skills_dir:, target_name:)
      FileUtils.mkdir_p(skills_dir)

      # Clean up the link left by an older skill name
      legacy_hyperfold = skills_dir.join('hyperfold')
      legacy_hyperfold.unlink if vault_skill_link?(legacy_hyperfold)

      store.list_skills.map do |skill|
        link_skill(skill: skill, skills_dir: skills_dir, target_name: target_name)
      end
    end

    # Never replaces a skill the user put there: only links that lead into a vault are ours.
    def link_skill(skill:, skills_dir:, target_name:)
      raise "不合法的 skill 名稱：#{skill[:name]}" unless File.basename(skill[:name]) == skill[:name] && !skill[:name].start_with?('.')

      target = skills_dir.join(skill[:name])
      source_dir = Pathname.new(skill[:path]).parent
      result = { target: target_name, skill: skill[:name], path: target.to_s, success: true }
      return result if target.symlink? && target.readlink.to_s == source_dir.to_s

      if (target.exist? || target.symlink?) && !vault_skill_link?(target)
        return result.merge(skipped: true, note: '已有您自己的同名 skill，未覆蓋')
      end

      target.unlink if target.symlink?
      File.symlink(source_dir.to_s, target.to_s)
      result
    rescue StandardError => e
      { target: target_name, skill: skill[:name], error: e.message, success: false }
    end

    def vault_skill_link?(path)
      path.symlink? && path.readlink.to_s.include?('/_global/skills/')
    end

    def inspect_mcp_config(name:, path:)
      data = read_json_file(path: path)
      command = data.dig('mcpServers', 'tesseract', 'command')
      {
        name: name,
        path: path.to_s,
        installed: !command.nil?,
        detected: true,
        command: command
      }
    rescue StandardError => e
      { name: name, path: path.to_s, installed: false, detected: true, error: e.message }
    end

    def write_mcp_server(name:, path:)
      SafeFile.with_lock do
        before = SafeFile.read(path)
        data = parse_config(before, path: path)
        unchanged = Marshal.load(Marshal.dump(data))
        data['mcpServers'] ||= {}
        raise "#{path} 的 mcpServers 格式不正確，未修改" unless data['mcpServers'].is_a?(Hash)

        # Keep any extra settings (env, args…) the user added to the entry.
        entry = data['mcpServers']['tesseract']
        data['mcpServers']['tesseract'] = (entry.is_a?(Hash) ? entry : {}).merge('command' => @mcp_bin)
        yield data if block_given?

        SafeFile.write(path, "#{JSON.pretty_generate(data)}\n", expected: before) unless data == unchanged
      end
      { name: name, path: path.to_s, success: true }
    rescue StandardError => e
      { name: name, path: path.to_s, error: e.message, success: false }
    end

    def read_json_file(path:)
      parse_config(SafeFile.read(path), path: path)
    end

    # Raises instead of falling back to {}: writing back an empty config would erase the
    # user's other settings.
    def parse_config(text, path:)
      return {} if text.nil? || text.strip.empty?
      if text.gsub(/"(?:\\.|[^"\\])*"/, '""').match?(%r{//|/\*})
        raise "#{path} 含有註解，自動改寫會遺失註解，未修改，請手動加入設定"
      end

      data = JSON.parse(text)
      raise "#{path} 不是 JSON 物件，未修改" unless data.is_a?(Hash)

      data
    rescue JSON::ParserError
      raise "#{path} 不是有效的 JSON，未修改，請先修正格式"
    end

    # Ensure Gemini CLI recognizes AGENTS.md alongside GEMINI.md so projects stay clean with a single AGENTS.md
    def ensure_gemini_context_filenames!(data:)
      context = data['context'] ||= {}
      raise 'settings.json 的 context 格式不正確，未修改' unless context.is_a?(Hash)

      # contextFileName is the pre-0.3 name of this setting.
      current = context['fileName'] || data['contextFileName'] || 'GEMINI.md'
      context['fileName'] = (Array(current) + ['AGENTS.md']).uniq
    end
  end
end
