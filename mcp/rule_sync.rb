# frozen_string_literal: true

require 'digest'
require 'json'
require 'open3'
require 'pathname'
require 'time'
require_relative 'safe_file'

module Tesseract
  # Brings the rules kept in the vault (the single source of truth) into the rule files each AI
  # tool reads on this machine. Tools that load `@file` lines get one line pointing at the vault;
  # the others get a copy. Only the marked Tesseract block is ever touched, and a file is written
  # only after the user approved that file once on this machine.
  class RuleSync
    START_PREFIX = '<!-- tesseract-rule-start'
    END_MARKER = '<!-- tesseract-rule-end -->'
    BLOCK = /<!-- tesseract-rule-start(?: hash=(\h+))? -->\n?(.*?)\n?<!-- tesseract-rule-end -->/m
    INCLUDE_LINE = /^@(?:~\/\.tesseract_rule\.md|\[tesseract_rule\]\([^)\n]+\))[ \t]*$/
    AGENTS_IMPORT = %r{^@(?:\./)?AGENTS\.md[ \t]*$}
    # One short link per machine: the real vault path contains spaces, which `@file` lines may not accept.
    RULE_LINK = '.tesseract_rule.md'
    # Antigravity truncates a rule file beyond this size.
    SIZE_WARNING_BYTES = 24_000

    EXTRA_PROJECT_FILES = {
      'claude' => 'CLAUDE.md',
      'gemini' => 'GEMINI.md',
      'cursor' => '.cursorrules',
      'windsurf' => '.windsurfrules'
    }.freeze

    Target = Struct.new(:key, :label, :path, :scope, :source, :shared, :optional, keyword_init: true)

    attr_reader :project_root

    def initialize(store, project_path: nil)
      @store = store
      @project_root = find_project_root(Pathname.new(project_path || store.cwd))
    end

    # The project's `tesseract` link, when it exists but does not lead to a folder in the vault.
    def broken_link
      return nil unless @project_root

      link = @project_root.join('tesseract')
      link.to_s unless project_domain_dir
    end

    # Re-points a dead link at the vault folder of the same name. Only the link itself is replaced.
    def repair_link
      return nil unless broken_link

      link = @project_root.join('tesseract')
      return nil if link.exist?

      domain_dir = @store.domains_root.join(link.readlink.basename)
      return nil unless domain_dir.directory?

      temp = @project_root.join(".tesseract-link-#{Process.pid}")
      File.symlink(domain_dir.to_s, temp.to_s)
      File.rename(temp.to_s, link.to_s)
      domain_dir.to_s
    end

    def targets(requested: [])
      global_targets + project_targets(requested)
    end

    # One entry per file: { target:, state:, message: }.
    # States: synced, stale, pending, denied, conflict, no_rules, error.
    def status(requested: [])
      targets(requested: requested).map { |target| inspect_target(target) }
    end

    # Updates every approved file that is out of date. Never touches an unapproved file.
    def sync(requested: [])
      SafeFile.with_lock do
        results = status(requested: requested).map do |entry|
          entry[:state] == :stale ? apply(entry[:target]) : entry
        end
        remove_unused_rule_link
        results
      end
    end

    def approve(selectors, requested: [])
      SafeFile.with_lock do
        # Resolved one by one: approving AGENTS.md can make CLAUDE.local.md unnecessary.
        results = select_targets(selectors, requested).filter_map do |target|
          next unless targets(requested: requested).any? { |t| t.path == target.path }

          result = apply(target)
          record(target, 'approved') if result[:state] == :updated || result[:state] == :synced
          result
        end
        remove_unused_rule_link
        results
      end
    end

    def deny(selectors, requested: [])
      SafeFile.with_lock do
        select_targets(selectors, requested).map do |target|
          record(target, 'denied')
          { target: target, state: :denied }
        end
      end
    end

    # Replaces a block the user edited by hand. The previous file is kept as a backup.
    def overwrite(selectors, requested: [])
      SafeFile.with_lock do
        select_targets(selectors, requested).map do |target|
          next { target: target, state: :pending } unless decision(target) == 'approved'

          apply(target, force: true)
        end
      end
    end

    # "all" deliberately leaves out files teammates would see; those must be named.
    def select_targets(selectors, requested = [])
      available = targets(requested: requested)
      Array(selectors).flat_map do |selector|
        next available.reject(&:shared) if selector.to_s == 'all'

        full = File.expand_path(selector.to_s, (@project_root || @store.cwd).to_s)
        found = available.find { |t| t.key == selector.to_s || t.path.to_s == full }
        raise ArgumentError, "找不到規則檔：#{selector}" unless found

        [found]
      end.uniq
    end

    def self.describe(entry)
      target = entry[:target]
      text = case entry[:state]
             when :updated then "✓ 已更新 #{target.path}"
             when :synced then "✓ 已是最新 #{target.path}"
             when :stale then "○ 有新版規則待更新 #{target.path}"
             when :pending then "？尚未授權 #{target.path}（#{target.label}）"
             when :denied then "— 您選擇不寫入 #{target.path}"
             when :no_rules then "— 知識庫尚無規則可同步至 #{target.path}"
             else "⚠ #{target.path}"
             end
      text += '（會進 git，團隊成員看得到）' if entry[:state] == :pending && target.shared
      text += "：#{entry[:message]}" if entry[:message]
      text += "（備份：#{entry[:backup]}）" if entry[:backup]
      text
    end

    # Short text placed at the top of the MCP instructions; nil when there is nothing to say.
    def notice(results)
      lines = []
      updated = results.select { |r| r[:state] == :updated }
      pending = results.select { |r| r[:state] == :pending && !r[:target].optional }
      problems = results.select { |r| %i[conflict error].include?(r[:state]) }

      if updated.any?
        lines << 'Rules were just refreshed from the vault. You may have loaded the old version: re-read ' \
                 "#{updated.map { |r| include_line(r[:target]) ? rule_link : r[:target].path }.uniq.join(', ')} before working."
      end
      if pending.any?
        lines << 'These rule files need the user\'s one-time approval. Ask the user in plain words, then call ' \
                 "tesseract_sync_project_rules with action \"approve\" or \"deny\": #{pending.map { |r| r[:target].path }.join(', ')}"
      end
      problems.each { |r| lines << "Tell the user: #{self.class.describe(r)}" }
      if broken_link
        lines << "Tell the user: the project link #{broken_link} does not lead to the vault, so project rules " \
                 'are not synced. Running `tesseract upgrade` in the project repairs it when possible.'
      end
      return nil if lines.empty?

      "# Tesseract Rule Sync Notice\n#{lines.map { |line| "- #{line}" }.join("\n")}\n"
    end

    private

    def home(path)
      Pathname.new(File.expand_path(path, '~'))
    end

    def global_targets
      list = []
      list << global('claude', 'Claude Code', '.claude/CLAUDE.md') if home('.claude').directory?
      # Antigravity and Gemini CLI both read this file, so one copy serves both.
      list << global('gemini', 'Antigravity / Gemini CLI', '.gemini/GEMINI.md') if home('.gemini').directory?
      if home('.codex').directory?
        # Codex ignores AGENTS.md when a non-empty override exists.
        override = home('.codex/AGENTS.override.md')
        file = override.file? && !override.zero? ? 'AGENTS.override.md' : 'AGENTS.md'
        list << global('codex', 'Codex', ".codex/#{file}")
      end
      list
    end

    def global(name, label, path)
      Target.new(key: "global-#{name}", label: "#{label} 全域規則", path: home(path), scope: :global,
                 source: '_global', shared: false, optional: false)
    end

    def project_targets(requested)
      domain_dir = project_domain_dir
      return [] unless domain_dir

      source = domain_dir.relative_path_from(real_vault).to_s
      shared = git_remote?
      agents = Target.new(key: 'agents', label: '各家 AI 的專案規則', path: @project_root.join('AGENTS.md'),
                          scope: :project, source: source, shared: shared, optional: false)
      list = [agents]

      if home('.claude').directory? && claude_local_needed?(agents)
        list << Target.new(key: 'claude-local', label: 'Claude Code 專案規則，不進 git',
                           path: @project_root.join('CLAUDE.local.md'), scope: :project, source: source,
                           shared: false, optional: false)
        agents.optional = shared
      end

      EXTRA_PROJECT_FILES.each do |key, filename|
        target = Target.new(key: key, label: "#{filename} 專案規則", path: @project_root.join(filename),
                            scope: :project, source: source, shared: shared, optional: true)
        list << target if requested.include?(key) || decision(target)
      end
      list
    end

    # Claude Code skips AGENTS.md as soon as any CLAUDE.md or CLAUDE.local.md exists in the
    # project or above it, so AGENTS.md alone is enough only when there is none.
    def claude_local_needed?(agents)
      carries_rules = decision(agents) == 'approved' || (!agents.shared && decision(agents).nil?)
      return true unless carries_rules

      claude_files.any? && !claude_reads_agents?
    end

    def claude_files
      user_level = home('.claude/CLAUDE.md')
      @project_root.ascend.flat_map do |dir|
        %w[CLAUDE.md .claude/CLAUDE.md CLAUDE.local.md].map { |name| dir.join(name) }
      end.select { |file| file.file? && file != user_level }
    end

    def claude_reads_agents?
      agents = @project_root.join('AGENTS.md')
      [@project_root.join('CLAUDE.md'), @project_root.join('CLAUDE.local.md')].any? do |file|
        next false unless file.file?

        same = agents.file? && file.realpath == agents.realpath
        same || outside_block(SafeFile.read(file)).match?(AGENTS_IMPORT)
      end
    end

    def outside_block(text)
      text.to_s.gsub(BLOCK, '')
    end

    def find_project_root(start)
      start.ascend do |dir|
        return nil if dir == Pathname.new(Dir.home)
        return dir if dir.join('tesseract').symlink?
      end
      nil
    end

    def real_vault
      @store.domains_root.realpath
    end

    def project_domain_dir
      return nil unless @project_root

      link = @project_root.join('tesseract')
      return nil unless link.directory?

      dir = link.realpath
      dir if inside_vault?(dir) && dir != real_vault
    end

    def inside_vault?(path)
      path.to_s.start_with?("#{real_vault}/")
    end

    def git(*args)
      out, _, status = Open3.capture3('git', '-C', @project_root.to_s, *args)
      status.success? ? out.strip : nil
    rescue StandardError
      nil
    end

    def git_remote?
      return @git_remote if defined?(@git_remote)

      @git_remote = !git('remote').to_s.empty?
    end

    # --- decisions -----------------------------------------------------------------------------

    def decisions_file
      SafeFile.state_dir.join('rule-sync.json')
    end

    # A damaged file raises, so lost decisions stop syncing instead of being guessed.
    def decisions
      text = SafeFile.read(decisions_file)
      data = text ? JSON.parse(text) : {}
      raise 'unexpected format' unless data.is_a?(Hash)

      data
    rescue StandardError => e
      raise "授權紀錄 #{decisions_file} 無法讀取（#{e.message}），已停止同步"
    end

    def decision(target)
      saved = decisions[target.path.to_s]
      # Approval covers one source only: another vault or project folder has to be asked about again.
      saved['status'] if saved && saved['source'] == source_path(target)
    end

    def source_path(target)
      real_vault.join(target.source, 'rule.md').to_s
    end

    def record(target, status)
      before = SafeFile.read(decisions_file)
      data = decisions
      data[target.path.to_s] = { 'status' => status, 'source' => source_path(target), 'at' => Time.now.iso8601 }
      SafeFile.write(decisions_file, "#{JSON.pretty_generate(data)}\n", expected: before)
    end

    # --- content -------------------------------------------------------------------------------

    def inspect_target(target)
      case decision(target)
      when 'denied' then { target: target, state: :denied }
      when 'approved'
        plan = plan(target)
        { target: target, state: plan[:state], message: plan[:message] }
      else
        plan = plan(target)
        state = plan[:state] == :no_rules ? :no_rules : :pending
        { target: target, state: state }
      end
    rescue StandardError => e
      { target: target, state: :error, message: e.message }
    end

    def apply(target, force: false)
      plan = plan(target, force: force)
      return { target: target, state: plan[:state], message: plan[:message] } unless plan[:state] == :stale

      point_rule_link_at_vault if include_line(target)
      if plan[:replace_link]
        target.path.unlink
        backup = SafeFile.write(target.path, plan[:content], expected: nil)
      elsif plan[:content] != plan[:before]
        backup = SafeFile.write(target.path, plan[:content], expected: plan[:before])
      end
      remove_legacy_gemini_include if target.key == 'global-gemini'
      keep_out_of_git(target.path) if target.key == 'claude-local'

      { target: target, state: :updated, backup: backup, message: size_warning(target, plan[:content], plan[:rules]) }
    rescue StandardError => e
      { target: target, state: :error, message: e.message }
    end

    def plan(target, force: false)
      if include_line(target) && rule_link_taken?
        return { state: :conflict,
                 message: "#{rule_link} 已存在，但不是 Tesseract 建立的連結，因此未寫入。" \
                          '請檢查該檔案，移走或改名後再執行 tesseract sync-rules' }
      end

      rules = rules_for(target)
      replace_link = target.path.symlink? && target.path.exist? && inside_vault?(target.path.realpath)
      if replace_link && target.scope == :project
        return { state: :conflict, message: '此檔案連結到知識庫內，為避免改到正本，未寫入' }
      end

      before = replace_link ? nil : SafeFile.read(target.path)
      text = before || ''
      starts = text.scan(START_PREFIX).size
      ends = text.scan(END_MARKER).size
      block = text.match(BLOCK)
      if starts > 1 || starts != ends || (starts == 1 && block.nil?)
        return { state: :conflict, message: 'Tesseract 標記不完整或重複，未修改，請先整理該檔案' }
      end

      # An untouched template usually means the vault has not finished downloading on this
      # machine. It must never replace rules that were already synced.
      if rules.nil?
        return { state: :no_rules } if target.scope == :global || block&.[](1)
      end

      body = body_for(target, rules, text)
      if block && block[1] && digest(block[2]) != block[1] && !force
        return { state: :conflict,
                 message: '區塊內容被手動修改過，未覆蓋。請把修改移到知識庫的 rule.md，' \
                          "或執行 tesseract sync-rules --overwrite #{target.path}" }
      end

      rendered = "#{START_PREFIX} hash=#{digest(body)} -->\n#{body}\n#{END_MARKER}"
      content = place(text, block, rendered, target)
      link_ready = include_line(target).nil? || rule_link_ready?
      return { state: :synced } if content == text && !replace_link && link_ready

      { state: :stale, content: content, before: before, replace_link: replace_link, rules: rules }
    end

    def place(text, block, rendered, target)
      if block
        around = [block.pre_match, block.post_match]
        # A line left over from before the marked block would load the rules twice.
        around.map! { |part| part.gsub(/#{INCLUDE_LINE.source}\n?/, '') } if target.scope == :global
        return around.join(rendered)
      end
      return text.sub(INCLUDE_LINE) { rendered } if target.scope == :global && text.match?(INCLUDE_LINE)
      return "#{rendered}\n" if text.empty?

      "#{text}#{text.end_with?("\n") ? "\n" : "\n\n"}#{rendered}\n"
    end

    def digest(body)
      Digest::SHA256.hexdigest(body)[0, 16]
    end

    def rules_for(target)
      file = target.scope == :global ? @store.global_dir.join('rule.md') : project_domain_dir.join('rule.md')
      text = SafeFile.read(file)
      return nil if text.nil? || text.strip.empty? || @store.default_rule?(text)

      # The rules may themselves mention the markers; those must not end the block early.
      text.strip.gsub('<!-- tesseract-rule-', '&lt;!-- tesseract-rule-')
    end

    def body_for(target, rules, text)
      return include_body(target) if include_line(target)

      if target.scope == :global
        return <<~MARKDOWN.strip
          > 由 Tesseract 自動同步，請勿直接修改此區塊；正本為知識庫的 `_global/rule.md`。
          > 若與本檔其他內容或專案規則衝突，以其他內容與專案規則為準。

          #{rules}
        MARKDOWN
      end

      parts = []
      if target.key == 'claude-local' && claude_must_import_agents?(text)
        parts << '@AGENTS.md'
        return parts.first if block_in_agents?
      end
      parts << project_guide(target.source)
      parts << rules if rules
      parts.join("\n\n")
    end

    def include_body(target)
      <<~MARKDOWN.strip
        > 由 Tesseract 自動管理，請勿直接修改此區塊；規則正本為知識庫的 `_global/rule.md`。
        > 若與本檔其他內容或專案規則衝突，以其他內容與專案規則為準。

        #{include_line(target)}

        若上面引用的規則沒有載入，開始工作前請先讀取 `#{rule_link}`；讀不到時，改呼叫 `tesseract_read_knowledge(topic: "rule", domain: "global")`。
      MARKDOWN
    end

    # The line this tool expands by itself at startup, or nil when it needs a copy of the rules.
    def include_line(target)
      case target.key
      when 'global-claude' then "@~/#{RULE_LINK}"
      # Antigravity does not expand `@~/`; it needs this form with an absolute path.
      when 'global-gemini' then "@[tesseract_rule](#{rule_link})"
      end
    end

    # With only a CLAUDE.local.md present, Claude Code would stop reading AGENTS.md.
    def claude_must_import_agents?(text)
      return false unless @project_root.join('AGENTS.md').file?
      return false if outside_block(text).match?(AGENTS_IMPORT)

      claude_files.all? { |file| file == @project_root.join('CLAUDE.local.md') }
    end

    def block_in_agents?
      SafeFile.read(@project_root.join('AGENTS.md')).to_s.match?(/#{START_PREFIX} hash=/)
    end

    def project_guide(domain)
      <<~MARKDOWN.strip
        ## Tesseract 專案規則與知識庫
        > 由 Tesseract 自動同步，請勿直接修改此區塊；正本為知識庫的 `#{domain}/rule.md`（專案內路徑 `tesseract/rule.md`）。

        本專案的 Tesseract Domain 為 `#{domain}`：
        1. **結案前主動沉澱知識**：解決未記錄的重大問題時，追加至 `troubleshooting` 主題（傳入 `append: true`）；確立重要架構決策時，記錄至 `adr-<name>` 主題。側重「為什麼這樣做」。
        2. **寫入方式**：呼叫 `tesseract_save_knowledge`，明確傳入 `domain: "#{domain}"`，並先在對話中簡述內容、提供具體 `summary`。無法使用 MCP 時，改用 `tesseract save <topic> -d #{domain} -s "摘要" -c "內容"`。
        3. **更新專案規則**：對 `rule` 主題使用 `append: true` 寫入知識庫，不要直接改這個區塊。
      MARKDOWN
    end

    def size_warning(target, content, rules)
      size = content.bytesize + (include_line(target) ? rules.bytesize : 0)
      return nil if target.path.basename.to_s.start_with?('CLAUDE') || size <= SIZE_WARNING_BYTES

      "規則共 #{size} bytes，超過 Antigravity 的 #{SIZE_WARNING_BYTES} bytes 上限，超出部分可能不會被讀取"
    end

    # --- the link that `@file` lines point at --------------------------------------------------

    def rule_link
      home(RULE_LINK)
    end

    def rule_link_target
      real_vault.join('_global/rule.md').to_s
    end

    def tesseract_rule_link?
      rule_link.symlink? && rule_link.readlink.to_s.end_with?('/_global/rule.md')
    end

    # Something of the user's own sits under that name: they have to look at it, it is never replaced.
    def rule_link_taken?
      !tesseract_rule_link? && (rule_link.symlink? || rule_link.exist?)
    end

    def rule_link_ready?
      rule_link.symlink? && rule_link.readlink.to_s == rule_link_target
    end

    def point_rule_link_at_vault
      return if rule_link_ready?

      temp = home("#{RULE_LINK}-#{Process.pid}")
      File.symlink(rule_link_target, temp.to_s)
      File.rename(temp.to_s, rule_link.to_s)
    end

    # Removes the link only if it is the one Tesseract made and nothing uses it.
    def remove_unused_rule_link
      return unless tesseract_rule_link?

      users = %w[.claude/CLAUDE.md .gemini/GEMINI.md .gemini/config/GEMINI.md].map { |path| home(path) }
      return if users.any? { |file| file.file? && SafeFile.read(file).match?(INCLUDE_LINE) }

      rule_link.unlink
    end

    # Antigravity reads ~/.gemini/GEMINI.md too, so the line in its older file would load the rules twice.
    def remove_legacy_gemini_include
      file = home('.gemini/config/GEMINI.md')
      return unless file.file?
      return file.unlink if file.symlink? && inside_vault?(file.realpath)

      text = SafeFile.read(file)
      cleaned = text.gsub(/#{INCLUDE_LINE.source}\n?/, '')
      SafeFile.write(file, cleaned, expected: text) unless cleaned == text
    end

    # .git/info/exclude is local to this clone, so the shared .gitignore stays untouched.
    def keep_out_of_git(path)
      return unless git('rev-parse', '--is-inside-work-tree') == 'true'
      return if git('check-ignore', '-q', path.to_s)
      return if git('ls-files', '--error-unmatch', path.to_s)

      exclude = File.expand_path(git('rev-parse', '--git-path', 'info/exclude'), @project_root.to_s)
      text = SafeFile.read(exclude)
      separator = text.nil? || text.empty? || text.end_with?("\n") ? '' : "\n"
      SafeFile.write(exclude, "#{text}#{separator}CLAUDE.local.md\n", expected: text)
    end
  end
end
