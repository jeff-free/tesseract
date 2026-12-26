# frozen_string_literal: true

require 'json'
require 'pathname'
require 'fileutils'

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

    # Symlinks _global/rule.md to ~/.tesseract_rule.md and configures native include directives
    # in machine-level global AI rule files:
    # - Google Antigravity: ~/.gemini/config/GEMINI.md -> @[tesseract_rule](/abs/path/.tesseract_rule.md)
    # - Gemini CLI:         ~/.gemini/GEMINI.md        -> @~/.tesseract_rule.md
    # - Claude Code:        ~/.claude/CLAUDE.md        -> @~/.tesseract_rule.md
    def install_global_rules(store)
      return [] unless store

      store.ensure_root_exists!
      global_rule = store.global_dir.join('rule.md')
      return [] unless global_rule.file?

      results = []

      # 0. Symlink _global/rule.md -> ~/.tesseract_rule.md
      tesseract_rule_link = Pathname.new(File.expand_path('~/.tesseract_rule.md'))
      results << link_global_rule_file(global_rule, tesseract_rule_link, 'Tesseract Global Rule (~/.tesseract_rule.md)')

      # 1. Google Antigravity Global Rule (~/.gemini/config/GEMINI.md)
      if antigravity_detected?
        gemini_config_root = Pathname.new(File.expand_path('~/.gemini/config'))
        FileUtils.mkdir_p(gemini_config_root)
        target = gemini_config_root.join('GEMINI.md')
        include_line = "@[tesseract_rule](#{tesseract_rule_link})"
        results << ensure_global_rule_include(target, include_line, 'Google Antigravity')
      end

      # 2. Gemini CLI Global Rule (~/.gemini/GEMINI.md)
      if gemini_cli_detected?
        gemini_root = Pathname.new(File.expand_path('~/.gemini'))
        FileUtils.mkdir_p(gemini_root)
        target = gemini_root.join('GEMINI.md')
        include_line = '@~/.tesseract_rule.md'
        results << ensure_global_rule_include(target, include_line, 'Gemini CLI')
      end

      # 3. Claude Code Global Rule (~/.claude/CLAUDE.md)
      claude_root = Pathname.new(File.expand_path('~/.claude'))
      if claude_root.exist?
        target = claude_root.join('CLAUDE.md')
        include_line = '@~/.tesseract_rule.md'
        results << ensure_global_rule_include(target, include_line, 'Claude Code')
      end

      results
    end

    def link_global_rule_file(source_file, target_path, target_name)
      target_path.unlink if target_path.symlink? || target_path.file?
      File.symlink(source_file.to_s, target_path.to_s)
      { target: target_name, path: target_path.to_s, source: source_file.to_s, success: true }
    rescue StandardError => e
      { target: target_name, path: target_path.to_s, error: e.message, success: false }
    end

    def ensure_global_rule_include(target_path, include_line, target_name)
      # Migrate away from legacy direct symlink without modifying the symlink target
      target_path.unlink if target_path.symlink?

      existing = target_path.file? ? target_path.read(encoding: 'UTF-8') : ''
      pattern = /^@(?:~\/\.tesseract_rule\.md|\[tesseract_rule\]\([^\)]+\))\s*$/

      updated = if existing.include?(include_line)
                  existing
                elsif existing.match?(pattern)
                  existing.sub(pattern, include_line)
                elsif existing.strip.empty?
                  "#{include_line}\n"
                else
                  "#{existing.rstrip}\n\n#{include_line}\n"
                end

      target_path.write(updated, encoding: 'UTF-8') unless target_path.file? && existing == updated
      { target: target_name, path: target_path.to_s, include: include_line, success: true }
    rescue StandardError => e
      { target: target_name, path: target_path.to_s, error: e.message, success: false }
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
      FileUtils.mkdir_p(path.parent)
      data = read_json_file(path: path)
      data['mcpServers'] ||= {}
      data['mcpServers']['tesseract'] = { 'command' => @mcp_bin }
      ensure_gemini_context_filenames!(data: data)

      path.write("#{JSON.pretty_generate(data)}\n", encoding: 'UTF-8')
      { name: 'Gemini CLI', path: path.to_s, success: true }
    rescue StandardError => e
      { name: 'Gemini CLI', path: path.to_s, error: e.message, success: false }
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

      # Clean up legacy broken symlinks
      legacy_hyperfold = skills_dir.join('hyperfold')
      legacy_hyperfold.unlink if legacy_hyperfold.symlink?

      results = []
      store.list_skills.each do |skill|
        target = skills_dir.join(skill[:name])
        source_dir = Pathname.new(skill[:path]).parent

        target.unlink if target.symlink? || target.file?
        FileUtils.rm_rf(target) if target.directory? && !target.symlink?

        begin
          File.symlink(source_dir.to_s, target.to_s)
          results << { target: target_name, skill: skill[:name], path: target.to_s, success: true }
        rescue StandardError => e
          results << { target: target_name, skill: skill[:name], error: e.message, success: false }
        end
      end
      results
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
      FileUtils.mkdir_p(path.parent)
      data = read_json_file(path: path)
      data['mcpServers'] ||= {}
      data['mcpServers']['tesseract'] = { 'command' => @mcp_bin }
      path.write("#{JSON.pretty_generate(data)}\n", encoding: 'UTF-8')

      { name: name, path: path.to_s, success: true }
    rescue StandardError => e
      { name: name, path: path.to_s, error: e.message, success: false }
    end

    def read_json_file(path:)
      return {} unless path.file?

      content = path.read(encoding: 'UTF-8').strip
      return {} if content.empty?

      JSON.parse(content)
    rescue StandardError
      {}
    end

    # Ensure Gemini CLI recognizes AGENTS.md alongside GEMINI.md so projects stay clean with a single AGENTS.md
    def ensure_gemini_context_filenames!(data:)
      current = data['contextFileName']
      case current
      when nil
        data['contextFileName'] = %w[GEMINI.md AGENTS.md]
      when String
        data['contextFileName'] = [current, 'AGENTS.md'].uniq
      when Array
        data['contextFileName'] = (current + ['AGENTS.md']).uniq
      end
    end
  end
end
