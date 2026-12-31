# frozen_string_literal: true

require 'json'
require 'yaml'
require 'fileutils'
require 'pathname'
require 'date'

module Tesseract
  class Store
    DEFAULT_ICLOUD_PATH = File.expand_path(
      '~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Tesseract'
    ).freeze
    GLOBAL_DIR_NAME = '_global'

    attr_reader :domains_root, :cwd

    def initialize(domains_root: nil, cwd: Dir.pwd)
      @domains_root = Pathname.new(
        domains_root || ENV['TESSERACT_DOMAINS'] || DEFAULT_ICLOUD_PATH
      )
      @cwd = Pathname.new(cwd)
      ensure_root_exists!
    end

    def global_dir
      @domains_root.join(GLOBAL_DIR_NAME)
    end

    def global_skills_dir
      global_dir.join('skills')
    end

    def ensure_root_exists!
      FileUtils.mkdir_p(global_dir.join('assets'))
      FileUtils.mkdir_p(global_skills_dir)
      ensure_index_file(global_dir, '_global',
                        'Global personal knowledge base, general architecture decisions, and cross-project preferences')
      ensure_rule_file(global_dir, '_global')
      ensure_default_skills!
    end

    def ensure_default_skills!
      hyperfold_dir = global_skills_dir.join('tesseract-hyperfold')
      FileUtils.mkdir_p(hyperfold_dir)
      skill_file = hyperfold_dir.join('SKILL.md')
      return if skill_file.exist?

      template_path = Pathname.new(File.expand_path('../templates/skills/tesseract-hyperfold/SKILL.md', __dir__))
      if template_path.file?
        FileUtils.cp(template_path, skill_file)
      else
        skill_file.write("# Tesseract Hyperfold Skill\n", encoding: 'UTF-8')
      end
    end

    def list_skills
      ensure_default_skills!
      skills = []
      glob_results = begin
        Dir.glob(global_skills_dir.join('*/SKILL.md')).sort
      rescue Errno::EPERM, Errno::EACCES => e
        warn "⚠️  Skills directory not accessible (#{e.message}) — skipping skill scan"
        []
      end
      glob_results.each do |file|
        dir_name = File.basename(File.dirname(file))
        content = begin
          File.read(file, encoding: 'UTF-8')
        rescue StandardError
          ''
        end
        frontmatter = parse_skill_frontmatter(content)
        skills << {
          id: dir_name,
          name: (frontmatter['name'] && !frontmatter['name'].to_s.strip.empty?) ? frontmatter['name'].to_s.strip : dir_name,
          description: (frontmatter['description'] && !frontmatter['description'].to_s.strip.empty?) ? frontmatter['description'].to_s.strip : 'Tesseract Skill',
          path: file
        }
      end
      skills
    end

    def read_skill(skill_name)
      target = global_skills_dir.join(skill_name.to_s, 'SKILL.md')
      return target.read(encoding: 'UTF-8') if target.file?

      # If skill_name is "hyperfold", also try "tesseract-hyperfold" and vice versa
      alt_name = skill_name.to_s.start_with?('tesseract-') ? skill_name.to_s.sub(/^tesseract-/, '') : "tesseract-#{skill_name}"
      alt_target = global_skills_dir.join(alt_name, 'SKILL.md')
      return alt_target.read(encoding: 'UTF-8') if alt_target.file?

      # Also search list_skills for matching id or name
      match = list_skills.find { |s| s[:name] == skill_name.to_s || s[:id] == skill_name.to_s || s[:name] == alt_name || s[:id] == alt_name }
      return File.read(match[:path], encoding: 'UTF-8') if match && File.file?(match[:path])

      nil
    end

    # Resolves domain name: "global" / "_global" -> _global folder, "auto" -> based on cwd, other -> subfolder
    def resolve_domain_dir(domain = 'auto')
      domain_str = domain.to_s.strip.downcase
      if domain_str == 'global' || domain_str == '_global' || domain_str == '.' || domain_str.empty?
        global_dir
      elsif domain_str == 'auto'
        detected = detect_domain_from_cwd
        detected ? @domains_root.join(detected) : global_dir
      else
        @domains_root.join(domain_str)
      end
    end

    def detect_domain_from_cwd
      # 1. Walk up from @cwd to find a `tesseract` symlink in cwd or any ancestor directory
      curr = @cwd
      while curr && curr.to_s != curr.parent.to_s
        symlink_path = curr.join('tesseract')
        if symlink_path.symlink?
          target = symlink_path.readlink.expand_path(curr)
          if target.to_s == @domains_root.to_s || target.to_s.start_with?("#{@domains_root}/")
            rel = target.relative_path_from(@domains_root).to_s
            return rel unless rel == '.' || rel.empty?
          else
            # Symlink points to a directory named after domain
            return target.basename.to_s
          end
        end

        # Check if directory name matches an existing domain in domains_root
        cand_name = curr.basename.to_s
        if cand_name != GLOBAL_DIR_NAME && @domains_root.join(cand_name).directory?
          return cand_name if curr.join('.git').exist? || curr == @cwd
        end

        break if curr == Pathname.new(Dir.home)

        curr = curr.parent
      end

      nil
    end

    def current_domain_name
      detected = detect_domain_from_cwd
      detected || '_global'
    end

    def list_domains
      domains = [GLOBAL_DIR_NAME]
      return domains unless @domains_root.exist?

      begin
        @domains_root.children.select(&:directory?).each do |dir|
          name = dir.basename.to_s
          next if name.start_with?('.') || name == 'assets' || name == GLOBAL_DIR_NAME

          domains << name
        end
      rescue Errno::EPERM, Errno::EACCES => e
        warn "⚠️  Domains directory not accessible (#{e.message})"
      end
      domains.sort
    end

    def list_topics(domain: 'auto')
      domain_dir = resolve_domain_dir(domain)
      return [] unless domain_dir.exist?

      topics = []
      domain_name = domain_dir == global_dir ? '_global' : domain_dir.basename.to_s

      domain_dir.children.select { |f| f.file? && f.extname == '.md' }.sort.each do |file|
        topic_name = file.basename('.md').to_s
        next if topic_name == 'index'

        title, tags = extract_title_and_tags(file)
        topics << {
          domain: domain_name,
          topic: topic_name,
          title: title,
          tags: tags,
          path: file.to_s,
          updated_at: file.mtime.strftime('%Y-%m-%d %H:%M')
        }
      end
      topics
    end

    def read_topic(domain: 'auto', topic: 'index')
      domain_dir = resolve_domain_dir(domain)
      clean_topic = topic.to_s.sub(/\.md$/, '')
      file_path = domain_dir.join("#{clean_topic}.md")

      unless file_path.exist?
        return {
          error: "Topic '#{clean_topic}' not found in domain '#{domain_dir.basename}'",
          found: false,
          path: file_path.to_s
        }
      end

      {
        domain: domain_dir == global_dir ? '_global' : domain_dir.basename.to_s,
        topic: clean_topic,
        content: file_path.read(encoding: 'UTF-8'),
        found: true,
        path: file_path.to_s
      }
    end

    def save_topic(topic:, content:, domain: 'auto', summary: nil, tags: [], append: false)
      domain_dir = resolve_domain_dir(domain)
      FileUtils.mkdir_p(domain_dir) unless domain_dir.exist?

      clean_topic = topic.to_s.sub(/\.md$/, '').strip
      raise ArgumentError, "Topic name cannot be 'index' or empty" if clean_topic.empty? || clean_topic == 'index'

      file_path = domain_dir.join("#{clean_topic}.md")
      is_new = !file_path.exist?

      # Format tags
      formatted_tags = Array(tags).map { |t| t.start_with?('#') ? t : "##{t}" }.uniq

      existing_content = is_new ? nil : file_path.read(encoding: 'UTF-8')
      should_append = !is_new && (append || auto_append_topic?(clean_topic, existing_content, content))

      # Process content to ensure proper title and tags (or append cleanly)
      final_content = if should_append
                        merge_appended_content(existing_content, content, formatted_tags)
                      else
                        format_topic_content(clean_topic, content, formatted_tags)
                      end
      file_path.write(final_content, encoding: 'UTF-8')

      # Ensure index.md exists and is updated
      domain_name = domain_dir == global_dir ? '_global' : domain_dir.basename.to_s
      ensure_index_file(domain_dir, domain_name)
      update_index_files_section(domain_dir)

      # Append Changelog entry
      today = Date.today.strftime('%Y-%m-%d')
      log_desc = summary || (is_new ? "Created #{clean_topic}" : "Updated #{clean_topic}")
      append_changelog(domain_dir, "- #{today}: #{log_desc} (AI)")

      action_desc = if is_new
                      'Created'
                    elsif should_append
                      'Updated (Appended)'
                    else
                      'Updated'
                    end
      msg_details = [
        "Successfully saved '#{clean_topic}' to #{domain_name} domain (#{action_desc}).",
        ("- Summary: #{log_desc}" if summary),
        ("- Tags: #{formatted_tags.join(' ')}" if formatted_tags.any?),
        "- Path: #{file_path}",
        '- Updated index.md and changelog.'
      ].compact.join("\n")

      {
        success: true,
        domain: domain_name,
        topic: clean_topic,
        is_new: is_new,
        appended: should_append,
        path: file_path.to_s,
        message: msg_details
      }
    end

    def search(query, domain: nil)
      q = query.to_s.downcase.strip
      return [] if q.empty?

      target_dirs = if domain
                      [resolve_domain_dir(domain)]
                    else
                      begin
                        @domains_root.children.select(&:directory?)
                      rescue Errno::EPERM, Errno::EACCES
                        []
                      end
                    end

      results = []

      target_dirs.each do |dir|
        next unless dir.exist?

        dom_name = dir == global_dir ? '_global' : dir.basename.to_s

        begin
          files = dir.children.select { |f| f.file? && f.extname == '.md' }
        rescue Errno::EPERM, Errno::EACCES
          next
        end

        files.each do |file|
          topic_name = file.basename('.md').to_s
          next if topic_name == 'index'

          content = begin
            file.read(encoding: 'UTF-8')
          rescue Errno::EPERM, Errno::EACCES
            next
          end

          # Match topic name, title, tags, or content body
          title, tags = extract_title_and_tags(file)
          match_topic = topic_name.downcase.include?(q)
          match_title = title.downcase.include?(q)
          match_tags = tags.any? { |t| t.downcase.include?(q) }
          match_content = content.downcase.include?(q)

          next unless match_topic || match_title || match_tags || match_content

          snippet = extract_snippet(content, q)
          results << {
            domain: dom_name,
            topic: topic_name,
            title: title,
            tags: tags,
            path: file.to_s,
            snippet: snippet
          }
        end
      end

      results
    end

    def create_domain(domain_name, description: 'Project knowledge domain')
      clean_name = domain_name.to_s.strip
      raise ArgumentError, 'Domain name contains invalid characters' unless clean_name.match?(/\A[a-zA-Z0-9_-]+\z/)

      domain_dir = @domains_root.join(clean_name)
      return { success: false, message: "Domain '#{clean_name}' already exists at #{domain_dir}" } if domain_dir.exist?

      FileUtils.mkdir_p(domain_dir.join('assets'))
      ensure_index_file(domain_dir, clean_name, description)
      ensure_rule_file(domain_dir, clean_name)
      update_index_files_section(domain_dir)

      {
        success: true,
        domain: clean_name,
        path: domain_dir.to_s,
        message: "Successfully created domain '#{clean_name}'"
      }
    end

    def reindex_all
      reindexed = []
      dirs = begin
        @domains_root.children.select(&:directory?)
      rescue Errno::EPERM, Errno::EACCES
        []
      end

      dirs.each do |dir|
        next unless dir.exist? && dir.join('index.md').exist?

        update_index_files_section(dir)
        reindexed << (dir == global_dir ? '_global' : dir.basename.to_s)
      end
      reindexed
    end

    def ensure_index_file(domain_dir, domain_name, description = 'Knowledge domain')
      index_file = domain_dir.join('index.md')
      return if index_file.exist?

      today = Date.today.strftime('%Y-%m-%d')
      content = <<~MARKDOWN
        # #{domain_name}

        ## Context
        #{description}

        ## Files
        （尚無知識檔案）

        ## Changelog
        - #{today}: Domain initialized
      MARKDOWN

      index_file.write(content, encoding: 'UTF-8')
    end

    def ensure_rule_file(domain_dir, domain_name)
      rule_file = domain_dir.join('rule.md')
      return if rule_file.exist?

      rule_file.write(default_rule_content(domain_name), encoding: 'UTF-8')
    end

    # True when a rule.md still holds nothing but the generated template.
    def default_rule?(text)
      body = ->(content) { content.lines.drop(1).join.strip }
      body.call(text.lstrip) == body.call(default_rule_content('any'))
    end

    def default_rule_content(domain_name)
      <<~MARKDOWN
        # #{domain_name} 專案 AI 規範與知識庫指南

        #rules #guidelines

        此檔案定義本專案特有的 AI 行為、程式風格與 Tesseract 知識庫強化規格。

        ## 1. 知識庫筆記與強化規範 (Tesseract Knowledge Rules)
        - 當確立重大架構或技術決策時：記錄至 `[[adr-<topic>]]`，並標記 `#architecture #adr`。
        - 當解決棘手問題或相依性衝突時：提煉根本成因與除錯步驟至 `[[troubleshooting]]`。
        - 格式要求：說明「為什麼這樣做（Why）」而非僅有「怎麼做（How）」，程式碼僅摘錄核心關鍵片段。

        ## 2. 專案開發指引 (Project Guidelines)
        - 主要語言與框架：
        - 測試指令：
        - 建置指令：
      MARKDOWN
    end

    def append_rule(rule_text, domain: 'auto', category: '提煉偏好與習慣 (Hyperfold)')
      return { success: false, error: 'Rule text cannot be empty' } if rule_text.to_s.strip.empty?

      domain_dir = resolve_domain_dir(domain)
      FileUtils.mkdir_p(domain_dir)
      ensure_rule_file(domain_dir, domain_dir.basename.to_s)

      rule_file = domain_dir.join('rule.md')
      content = rule_file.read(encoding: 'UTF-8')
      clean_rule = rule_text.strip.sub(/^[-*]\s*/, '')

      # Avoid duplicate rules
      return { success: true, path: rule_file.to_s, rule: clean_rule, duplicate: true } if content.include?(clean_rule)

      header = "## #{category}"
      content = if content.include?(header)
                  # Append right after the header section
                  content.sub(/(#{Regexp.escape(header)}.*?)(\n## |\z)/m) do
                    prefix = Regexp.last_match(1).rstrip
                    suffix = Regexp.last_match(2)
                    "#{prefix}\n- #{clean_rule}\n#{suffix}"
                  end
                else
                  "#{content.rstrip}\n\n#{header}\n- #{clean_rule}\n"
                end

      rule_file.write(content, encoding: 'UTF-8')
      { success: true, path: rule_file.to_s, rule: clean_rule, duplicate: false }
    end

    private

    def parse_skill_frontmatter(content)
      if content =~ /\A---\s*\n(.*?)\n---(?:\s*\n|\z)/m
        raw_yaml = Regexp.last_match(1)
        begin
          parsed = YAML.safe_load(raw_yaml)
          return parsed.transform_keys(&:to_s) if parsed.is_a?(Hash)
        rescue Psych::SyntaxError, StandardError
          # Fallback to simple line extraction for loosely formatted frontmatter
        end
      end

      result = {}
      name_match = content.match(/^name:\s*(.+)$/)
      desc_match = content.match(/^description:\s*(.+)$/)
      result['name'] = name_match[1].strip if name_match
      result['description'] = desc_match[1].strip if desc_match
      result
    end

    def extract_title_and_tags(file_or_content)
      content = file_or_content.is_a?(Pathname) ? file_or_content.read(encoding: 'UTF-8') : file_or_content.to_s
      lines = content.lines

      title = lines.find do |l|
        l.start_with?('# ')
      end&.sub(/^#\s*/, '')&.strip || (file_or_content.is_a?(Pathname) ? file_or_content.basename('.md').to_s : 'Untitled')
      tags = []
      lines.each do |l|
        tags += l.scan(%r{#[a-zA-Z0-9_\-/]+})
      end

      [title, tags.uniq]
    end

    def extract_snippet(content, query)
      lines = content.lines
      matching_line = lines.find { |l| l.downcase.include?(query) }
      if matching_line
        matching_line.strip[0..150]
      else
        lines.first(3).map(&:strip).reject(&:empty?).join(' ')[0..150]
      end
    end

    def format_topic_content(topic, content, tags)
      lines = content.strip.lines
      has_h1 = lines.any? { |l| l.start_with?('# ') }

      res = []
      res << "# #{topic.capitalize.tr('-', ' ')}\n\n" unless has_h1

      lines.each { |l| res << l }

      # If tags provided and not yet in content, add them near the top
      if tags.any? && !lines.join.include?(tags.first)
        idx = res.find_index { |l| l.start_with?('# ') }
        if idx
          res.insert(idx + 1, "\n#{tags.join(' ')}\n")
        else
          res.unshift("#{tags.join(' ')}\n\n")
        end
      end

      res.join
    end

    def auto_append_topic?(clean_topic, existing_content, new_content)
      return false unless clean_topic == 'troubleshooting'
      return false if existing_content.nil? || existing_content.strip.empty?
      return false if new_content.to_s.include?(existing_content.strip)

      existing_h2s = existing_content.lines.select { |l| l.start_with?('## ') }.map(&:strip)
      if existing_h2s.any?
        existing_h2s.none? { |h2| new_content.to_s.include?(h2) }
      else
        existing_content.strip.length > 50
      end
    end

    def merge_appended_content(existing_content, new_content, tags)
      raw_new = new_content.to_s.strip
      return existing_content if raw_new.empty? || existing_content.include?(raw_new)

      existing_lines = existing_content.lines
      existing_h1 = existing_lines.find { |l| l.start_with?('# ') }&.strip

      new_lines = raw_new.lines
      if new_lines.first&.start_with?('# ')
        first_h1 = new_lines.first.strip
        if existing_h1 && first_h1.downcase == existing_h1.downcase
          new_lines.shift
          new_lines.shift while new_lines.first && new_lines.first.strip.empty?
        else
          # Demote standalone H1 entry title to H2 section heading
          new_lines[0] = "## #{first_h1.sub(/^#\s+/, '')}\n"
        end
      end

      missing_tags = Array(tags).reject { |t| existing_content.include?(t) || raw_new.include?(t) }
      tag_line = missing_tags.any? ? "\n#{missing_tags.join(' ')}\n" : ''

      "#{existing_content.rstrip}\n\n---\n\n#{new_lines.join.strip}#{tag_line}\n"
    end

    def update_index_files_section(domain_dir)
      index_file = domain_dir.join('index.md')
      return unless index_file.exist?

      # Collect all markdown files
      md_files = domain_dir.children.select { |f| f.file? && f.extname == '.md' && f.basename.to_s != 'index.md' }.sort

      files_block = if md_files.empty?
                      "（尚無知識檔案）\n"
                    else
                      md_files.map do |file|
                        topic_name = file.basename('.md').to_s
                        title, tags = extract_title_and_tags(file)
                        tag_str = tags.any? ? " #{tags.join(' ')}" : ''
                        "- [[#{topic_name}]] — #{title}#{tag_str}"
                      end.join("\n") + "\n"
                    end

      content = index_file.read(encoding: 'UTF-8')

      # Replace ## Files section
      new_content = content.sub(/## Files\n.*?(?=\n## |\Z)/m, "## Files\n#{files_block}")
      # If replacement did not happen (section missing), append it
      new_content += "\n## Files\n#{files_block}" unless new_content.include?('## Files')

      index_file.write(new_content, encoding: 'UTF-8')
    end

    def append_changelog(domain_dir, entry)
      index_file = domain_dir.join('index.md')
      return unless index_file.exist?

      content = index_file.read(encoding: 'UTF-8')
      new_content = if content.include?('## Changelog')
                      content.rstrip + "\n#{entry}\n"
                    else
                      "#{content.rstrip}\n\n## Changelog\n#{entry}\n"
                    end
      index_file.write(new_content, encoding: 'UTF-8')
    end
  end
end
