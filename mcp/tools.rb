# frozen_string_literal: true

require 'json'
require_relative 'rule_sync'

module Tesseract
  module Tools
    TOOLS_LIST = [
      {
        name: 'tesseract_read_knowledge',
        description: 'Read a topic or index from the Tesseract knowledge base (global or project domain).',
        inputSchema: {
          type: 'object',
          properties: {
            topic: {
              type: 'string',
              description: 'Topic name to read (e.g. "index", "rule", "database-schema", "auth-flow"). Default is "index".'
            },
            domain: {
              type: 'string',
              description: 'Domain name (e.g. "journapy", "tesseract", "global", or "auto"). IMPORTANT: When working in a known project, explicitly pass the project domain name instead of relying on "auto". Defaults to "auto".'
            }
          },
          required: []
        }
      },
      {
        name: 'tesseract_save_knowledge',
        description: 'Proactively save or update a durable knowledge topic in Tesseract. ' \
                     'CRITICAL: (1) Autonomously invoke this tool whenever resolving non-trivial bugs, establishing architectural patterns/decisions, or discovering gotchas. ' \
                     '(2) Before calling this tool, briefly output 1 sentence in chat explaining what is being saved and why. ' \
                     '(3) Always provide a clear, informative summary explaining the change for user approval prompts and changelogs. ' \
                     '(4) Always pass the explicit project domain name (e.g. "journapy") when saving project knowledge so it does not fall back to "_global". ' \
                     'Automatically updates index.md and changelog.',
        inputSchema: {
          type: 'object',
          properties: {
            topic: {
              type: 'string',
              description: 'Topic name (without .md extension, e.g. "api-design", "troubleshooting").'
            },
            summary: {
              type: 'string',
              description: 'Clear 1-sentence summary of what is being recorded and why. Crucial: Displayed directly in user confirmation/approval dialogs and recorded in index.md Changelog.'
            },
            content: {
              type: 'string',
              description: 'The Markdown content to save for this topic.'
            },
            tags: {
              type: 'array',
              items: { type: 'string' },
              description: 'Optional tags to associate with this topic (e.g. ["#auth", "#security"]).'
            },
            domain: {
              type: 'string',
              description: 'Target domain (explicit project domain name like "journapy", "global" for cross-project root vault, or "auto"). Always prefer explicit project domain name over "auto". Defaults to "auto".'
            },
            append: {
              type: 'boolean',
              description: 'Optional. If true, appends the new content to the existing topic file instead of overwriting it. Strongly recommended when adding entries to cumulative topics like "troubleshooting".'
            }
          },
          required: %w[topic summary content]
        }
      },
      {
        name: 'tesseract_search_knowledge',
        description: 'Search for keywords, topics, or tags across the Tesseract knowledge base.',
        inputSchema: {
          type: 'object',
          properties: {
            query: {
              type: 'string',
              description: 'Search term or tag (e.g. "JWT", "#database", "cors workaround").'
            },
            domain: {
              type: 'string',
              description: 'Optional domain to limit search to ("auto", "global", or specific domain name). Leave blank to search all domains.'
            }
          },
          required: ['query']
        }
      },
      {
        name: 'tesseract_list_topics',
        description: 'List all knowledge topics and metadata in a domain or all domains.',
        inputSchema: {
          type: 'object',
          properties: {
            domain: {
              type: 'string',
              description: 'Domain to list ("auto", "global", or specific domain name). Defaults to "auto".'
            }
          },
          required: []
        }
      },
      {
        name: 'tesseract_get_domain_status',
        description: 'Get status of Tesseract knowledge base, detected active domain, and list of all domains.',
        inputSchema: {
          type: 'object',
          properties: {},
          required: []
        }
      },
      {
        name: 'tesseract_create_domain',
        description: 'Create a new project domain in the Tesseract knowledge vault.',
        inputSchema: {
          type: 'object',
          properties: {
            domain: {
              type: 'string',
              description: 'Name of the new domain (alphanumeric, underscores, hyphens).'
            },
            description: {
              type: 'string',
              description: 'Brief description of the domain scope and purpose.'
            }
          },
          required: ['domain']
        }
      },
      {
        name: 'tesseract_sync_project_rules',
        description: 'Copy the rules kept in the Tesseract vault into the rule files AI tools read on this machine (global and current project). ' \
                     'Only the marked Tesseract block is changed. "sync" updates files the user already approved and lists the ones still waiting for approval. ' \
                     'CRITICAL: use "approve", "deny" or "overwrite" only after the user explicitly said so for those exact files in this conversation.',
        inputSchema: {
          type: 'object',
          properties: {
            action: {
              type: 'string',
              enum: %w[sync status approve deny overwrite],
              description: '"sync" (default), "status" (read-only), "approve"/"deny" (record the user\'s decision for paths), "overwrite" (replace a block the user edited by hand; a backup is kept).'
            },
            paths: {
              type: 'array',
              items: { type: 'string' },
              description: 'Files the decision applies to, exactly as listed by "status". Required for approve, deny and overwrite.'
            },
            targets: {
              type: 'array',
              items: { type: 'string' },
              description: 'Optional extra project files to offer: "claude" (CLAUDE.md), "gemini" (GEMINI.md), "cursor" (.cursorrules), "windsurf" (.windsurfrules).'
            },
            project_path: {
              type: 'string',
              description: 'Optional project root path. Defaults to active project working directory.'
            }
          },
          required: []
        }
      },
      {
        name: 'tesseract_hyperfold',
        description: 'Commit 4D Hyperfold results: atomically records extracted rules into rule.md, updates topic content with backlinks, and registers index.md changelog.',
        inputSchema: {
          type: 'object',
          properties: {
            topic: {
              type: 'string',
              description: 'Topic name (e.g. "auth-flow", "db-schema").'
            },
            content: {
              type: 'string',
              description: 'Optional updated Markdown content for this topic.'
            },
            rule: {
              type: 'string',
              description: 'Optional extracted engineering rule or preference to append to rule.md.'
            },
            rule_domain: {
              type: 'string',
              description: 'Domain for the rule: "auto" (current project rule.md) or "global" (_global/rule.md). Defaults to "auto".'
            },
            backlinks: {
              type: 'array',
              items: { type: 'string' },
              description: 'Optional array of backlinks to append or weave into the topic (e.g. ["[[security-spec]]"]).'
            },
            summary: {
              type: 'string',
              description: '1-sentence summary for the index.md changelog.'
            },
            tags: {
              type: 'array',
              items: { type: 'string' },
              description: 'Tags to associate with this topic.'
            },
            domain: {
              type: 'string',
              description: 'Target domain for the topic ("auto", "global", etc.). Defaults to "auto".'
            }
          },
          required: ['topic']
        }
      }
    ].freeze

    # `confirm` asks the user directly and returns :approve, :deny or :cancel. It is nil when the
    # client cannot show such a question; the AI then has to ask in the conversation.
    def self.handle_tool_call(store, name, arguments, confirm: nil)
      args = arguments || {}

      case name
      when 'tesseract_read_knowledge'
        topic = args['topic'] || 'index'
        domain = args['domain'] || 'auto'
        result = store.read_topic(domain: domain, topic: topic)
        if result[:found]
          format_text(result[:content])
        else
          format_text("Error: #{result[:error]} (Path: #{result[:path]})")
        end

      when 'tesseract_save_knowledge'
        topic = args['topic']
        content = args['content']
        domain = args['domain'] || 'auto'
        summary = args['summary']
        tags = args['tags'] || []
        append = args['append'] == true || args['append'].to_s.downcase == 'true'

        raise ArgumentError, 'Topic and content are required' unless topic && content

        # Ensure summary fallback if client omitted it
        summary ||= (content.lines.find { |l| l.strip.start_with?('#') }&.sub(/^#+\s*/, '')&.strip || "Updated #{topic}")

        is_rule = topic.to_s.strip.sub(/\.md\z/, '') == 'rule'
        # Saving without append replaces the whole rule file, so keep the previous version.
        SafeFile.backup(store.resolve_domain_dir(domain).join('rule.md').to_s) if is_rule

        result = store.save_topic(
          topic: topic,
          content: content,
          domain: domain,
          summary: summary,
          tags: tags,
          append: append
        )
        message = result[:message]
        message += "\n\n#{sync_report(store)}" if is_rule
        format_text(message)

      when 'tesseract_search_knowledge'
        query = args['query']
        domain = args['domain']
        results = store.search(query, domain: domain)

        if results.empty?
          format_text("No knowledge entries found matching '#{query}'.")
        else
          text = "### Tesseract Search Results for '#{query}' (#{results.size} matches):\n\n"
          results.each do |r|
            tag_str = r[:tags].any? ? " (#{r[:tags].join(' ')})" : ''
            text += "- **[#{r[:domain]}] [[#{r[:topic]}]]**: #{r[:title]}#{tag_str}\n"
            text += "  > #{r[:snippet]}\n\n"
          end
          format_text(text)
        end

      when 'tesseract_list_topics'
        domain = args['domain'] || 'auto'
        topics = store.list_topics(domain: domain)
        active_domain = store.resolve_domain_dir(domain).basename.to_s
        active_domain = 'global' if store.resolve_domain_dir(domain) == store.domains_root

        if topics.empty?
          format_text("Domain '#{active_domain}' has no knowledge topics yet (only index.md).")
        else
          text = "### Knowledge Topics in Domain '#{active_domain}' (#{topics.size} topics):\n\n"
          topics.each do |t|
            tag_str = t[:tags].any? ? " #{t[:tags].join(' ')}" : ''
            text += "- **[[#{t[:topic]}]]** — #{t[:title]}#{tag_str} *(Updated: #{t[:updated_at]})*\n"
          end
          format_text(text)
        end

      when 'tesseract_get_domain_status'
        domains = store.list_domains
        current = store.current_domain_name
        text = <<~STATUS
          ### Tesseract Knowledge Base Status
          - **Vault Root**: `#{store.domains_root}`
          - **Working Directory**: `#{store.cwd}`
          - **Detected Active Domain**: `#{current}`
          - **Total Domains**: #{domains.size} (#{domains.join(', ')})
        STATUS
        format_text(text)

      when 'tesseract_create_domain'
        domain = args['domain']
        desc = args['description'] || 'Project knowledge domain'
        res = store.create_domain(domain, description: desc)
        format_text(res[:message])

      when 'tesseract_sync_project_rules'
        res = sync_project_rules(
          store,
          action: args['action'] || 'sync',
          paths: args['paths'] || [],
          targets: args['targets'] || [],
          project_path: args['project_path'],
          confirm: confirm
        )
        format_text(res[:message])

      when 'tesseract_hyperfold'
        topic = args['topic']
        content = args['content']
        rule = args['rule']
        rule_domain = args['rule_domain'] || 'auto'
        backlinks = args['backlinks'] || []
        domain = args['domain'] || 'auto'
        summary = args['summary'] || 'Hyperfold review and reinforcement'
        tags = args['tags'] || []

        reports = []

        # 1. Append rule if provided
        if rule && !rule.strip.empty?
          rule_res = store.append_rule(rule, domain: rule_domain)
          if rule_res[:success]
            dup_msg = rule_res[:duplicate] ? ' (already existed)' : ''
            reports << "✦ Rule committed to #{File.basename(rule_res[:path])}#{dup_msg}: \"#{rule_res[:rule]}\""
            reports << sync_report(store)
          else
            reports << "⚠ Failed to commit rule: #{rule_res[:error]}"
          end
        end

        # 2. Update content (or load existing topic when only backlinks are supplied)
        target_content = content
        if (target_content.nil? || target_content.strip.empty?) && backlinks.any?
          existing = store.read_topic(domain: domain, topic: topic)
          if existing[:found]
            target_content = existing[:content]
          else
            reports << "⚠ Skipped backlinks: topic [[#{topic}]] does not exist yet and no content was provided."
          end
        end

        if target_content && !target_content.strip.empty?
          if backlinks.any?
            missing_links = backlinks.reject { |link| target_content.include?(link) }
            if missing_links.any?
              backlinks_header = '## 維度關聯 (Hyperfold Backlinks)'
              links_lines = missing_links.map { |link| "- #{link}" }.join("\n")
              target_content = if target_content.include?(backlinks_header)
                                 target_content.sub(/(#{Regexp.escape(backlinks_header)}.*?)(\n## |\z)/m) do
                                   prefix = Regexp.last_match(1).rstrip
                                   suffix = Regexp.last_match(2)
                                   "#{prefix}\n#{links_lines}\n#{suffix}"
                                 end
                               else
                                 "#{target_content.rstrip}\n\n#{backlinks_header}\n#{links_lines}\n"
                               end
            end
          end

          save_res = store.save_topic(
            topic: topic,
            content: target_content,
            domain: domain,
            summary: summary,
            tags: tags
          )
          reports << "✦ Topic updated: #{save_res[:message]}"
        end

        reports << "✦ Hyperfold complete for topic [[#{topic}]]." if reports.empty?
        format_text("### ⬡ Tesseract Hyperfold Applied\n\n#{reports.join("\n")}")

      else
        raise ArgumentError, "Unknown tool: #{name}"
      end
    rescue StandardError => e
      format_text("Tesseract Tool Error: #{e.message}")
    end

    def self.sync_project_rules(store, action: 'sync', paths: [], targets: [], project_path: nil, confirm: nil)
      sync = RuleSync.new(store, project_path: project_path)
      requested = Array(targets).map { |t| t.to_s.downcase } & RuleSync::EXTRA_PROJECT_FILES.keys
      paths = Array(paths)
      raise ArgumentError, 'paths is required for this action' if %w[approve deny overwrite].include?(action) && paths.empty?

      if %w[approve overwrite].include?(action) && confirm
        files = sync.select_targets(paths, requested)
        case confirm.call("Tesseract 要更新以下規則檔（只更新 Tesseract 區塊，修改前會先備份）：\n" \
                          "#{files.map { |t| "- #{t.path}#{'（會進 git，團隊成員看得到）' if t.shared}" }.join("\n")}")
        when :deny then action = 'deny'
        when :cancel then return { success: false, results: [], message: '使用者尚未決定，未修改任何檔案。' }
        end
      end

      results = case action
                when 'sync' then sync.sync(requested: requested)
                when 'status' then sync.status(requested: requested)
                when 'approve' then sync.approve(paths, requested: requested)
                when 'deny' then sync.deny(paths, requested: requested)
                when 'overwrite' then sync.overwrite(paths, requested: requested)
                else raise ArgumentError, "Unknown action: #{action}"
                end

      lines = results.map { |entry| "- #{RuleSync.describe(entry)}" }
      lines << "- ⚠ 專案連結已失效，專案規則未同步：#{sync.broken_link}" if sync.broken_link
      lines << '- 目前目錄尚未連結知識庫，只處理全域規則（可執行 tesseract link）' unless sync.project_root
      {
        success: results.none? { |entry| %i[error conflict].include?(entry[:state]) },
        results: results,
        message: "Tesseract 規則同步：\n#{lines.join("\n")}"
      }
    end

    # The vault write already succeeded, so a sync problem is reported rather than raised.
    def self.sync_report(store)
      sync_project_rules(store)[:message]
    rescue StandardError => e
      "⚠ 規則已存入知識庫，但本機同步失敗：#{e.message}"
    end

    def self.format_text(text)
      {
        content: [
          {
            type: 'text',
            text: text.to_s
          }
        ]
      }
    end
  end
end
