#!/usr/bin/env ruby
# frozen_string_literal: true

if RUBY_VERSION < '3.0.0'
  $stderr.puts "[Tesseract MCP] Error: Ruby 3.0.0 or higher is required. Found #{RUBY_VERSION}"
  exit 1
end

# MCP clients may spawn the server without LANG/LC_ALL, so Ruby defaults to US-ASCII and
# returns non-ASCII filenames (e.g. Chinese topic names) as ASCII-8BIT. Mixing those with
# UTF-8 file content raises Encoding::CompatibilityError in cross-domain search.
Encoding.default_external = Encoding::UTF_8

require_relative 'store'
require_relative 'prompts'
require_relative 'tools'
require 'json'
require 'logger'
require 'timeout'

module Tesseract
  class MCPServer
    SERVER_NAME = 'tesseract-mcp'
    SERVER_VERSION = '1.0.0'
    SUPPORTED_PROTOCOL_VERSIONS = %w[2025-11-25 2025-06-18 2025-03-26 2024-11-05].freeze
    PROTOCOL_VERSION = SUPPORTED_PROTOCOL_VERSIONS.first

    # iCloud may still be downloading the vault; do not hold up the AI tool for that.
    RULE_SYNC_TIMEOUT = 5

    attr_reader :store

    def initialize(domains_root: nil, cwd: Dir.pwd)
      @store = Store.new(domains_root: domains_root, cwd: cwd)
      @queued_lines = []
      @client_asks_user = false
      self.class.force_utf8_stdio!
      # Unbuffered stderr: if the process dies (uncaught exception, SIGKILL), a buffered
      # log line would be lost and the client would only see "Connection closed".
      $stderr.sync = true
      @logger = Logger.new($stderr)
      @logger.level = ENV['DEBUG'] ? Logger::DEBUG : Logger::INFO
      @logger.formatter = proc do |severity, datetime, _progname, msg|
        "[#{datetime.strftime('%Y-%m-%d %H:%M:%S')}] [#{severity}] [Tesseract MCP] #{msg}\n"
      end
    end

    # MCP messages are UTF-8 JSON, but Ruby derives IO encodings from the locale and the
    # process launched by an MCP client usually has no LANG/LC_ALL — so stdin defaults to
    # US-ASCII and any multi-byte character in a request makes String#strip raise
    # Encoding::CompatibilityError, killing the server mid-conversation.
    def self.force_utf8_stdio!
      $stdin.set_encoding(Encoding::UTF_8)
      $stdout.set_encoding(Encoding::UTF_8)
      $stderr.set_encoding(Encoding::UTF_8)
    rescue StandardError => e
      warn "[Tesseract MCP] Could not force UTF-8 on stdio: #{e.class}: #{e.message}"
    end

    def start
      @logger.info("Starting Tesseract MCP Server v#{SERVER_VERSION} (Ruby #{RUBY_VERSION})")
      @logger.info("Vault root: #{@store.domains_root}")
      @logger.info("Working directory: #{@store.cwd}")

      while (line = @queued_lines.shift || $stdin.gets)
        # Every step here — including #strip — must sit inside the rescue: a malformed or
        # mis-encoded line is a bad message, not a reason to drop the connection.
        begin
          trimmed = normalise_line(line)
          next if trimmed.empty?

          @logger.debug("Received raw: #{trimmed}")
          request = JSON.parse(trimmed)
          handle_message(request)
        rescue JSON::ParserError => e
          @logger.error("JSON parse error: #{e.message}")
          send_error(nil, -32_700, "Parse error: #{e.message}")
        rescue StandardError => e
          @logger.error("Unexpected error: #{e.class}: #{e.message}\n#{e.backtrace&.first(5)&.join("\n")}")
          send_error(nil, -32_603, "Internal server error: #{e.message}")
        end
      end
    rescue Interrupt
      @logger.info('Shutting down Tesseract MCP Server gracefully.')
    end

    private

    # Tags the incoming bytes as UTF-8 regardless of the locale Ruby booted with, so a
    # multi-byte request cannot raise on #strip. Invalid bytes are replaced rather than
    # raising — JSON.parse then reports a parse error the client can actually read.
    def normalise_line(line)
      utf8 = line.dup.force_encoding(Encoding::UTF_8)
      utf8 = utf8.scrub('?') unless utf8.valid_encoding?
      utf8.strip
    end

    def handle_message(req)
      id = req['id']
      method = req['method']
      params = req['params'] || {}

      # A late answer to a question we stopped waiting for
      return if method.nil? && (req.key?('result') || req.key?('error'))

      # Notifications (no id)
      if id.nil?
        handle_notification(method, params)
        return
      end

      case method
      when 'initialize'
        handle_initialize(id, params)
      when 'ping'
        send_response(id, {})
      when 'tools/list'
        send_response(id, { tools: Tools::TOOLS_LIST })
      when 'tools/call'
        handle_tool_call(id, params)
      when 'resources/list'
        handle_resources_list(id, params)
      when 'resources/read'
        handle_resources_read(id, params)
      when 'prompts/list'
        send_response(id, { prompts: Prompts.list_prompts(@store) })
      when 'prompts/get'
        handle_prompts_get(id, params)
      else
        @logger.warn("Method not found: #{method}")
        send_error(id, -32_601, "Method not found: #{method}")
      end
    end

    def handle_notification(method, _params)
      case method
      when 'notifications/initialized'
        @logger.info('Client connection initialized successfully.')
      when 'notifications/cancelled'
        @logger.info('Client cancelled request.')
      else
        @logger.debug("Received notification: #{method}")
      end
    end

    def handle_initialize(id, params)
      client_info = params['clientInfo'] || {}
      @logger.info("Connected to client: #{client_info['name']} v#{client_info['version']}")

      # Extract workspace root from initialize params if provided
      root_uri = params['rootUri'] || params['rootPath'] || params.dig('workspaceFolders', 0, 'uri')
      if root_uri
        workspace_path = uri_to_path(root_uri)
        if workspace_path && File.directory?(workspace_path)
          @logger.info("Setting workspace CWD from client initialize: #{workspace_path}")
          @store = Store.new(domains_root: @store.domains_root, cwd: workspace_path)
        end
      end

      # An empty elicitation capability means form mode, the only one used here.
      elicitation = params.dig('capabilities', 'elicitation')
      @client_asks_user = elicitation.is_a?(Hash) && (elicitation.empty? || elicitation.key?('form'))

      requested_version = params['protocolVersion'].to_s
      negotiated_version = if SUPPORTED_PROTOCOL_VERSIONS.include?(requested_version)
                             requested_version
                           else
                             PROTOCOL_VERSION
                           end

      send_response(id, {
        protocolVersion: negotiated_version,
        capabilities: {
          tools: {},
          resources: {},
          prompts: {}
        },
        serverInfo: {
          name: SERVER_NAME,
          version: SERVER_VERSION
        },
        instructions: [rule_sync_notice, Prompts::INSTRUCTIONS].compact.join("\n")
      })
    end

    # Runs before the reply so rule files are as fresh as possible when the AI reads them. The
    # notice comes first because some clients cut long instructions short.
    def rule_sync_notice
      Timeout.timeout(RULE_SYNC_TIMEOUT) do
        sync = RuleSync.new(@store)
        results = sync.sync
        results.each { |entry| @logger.info("Rule sync: #{RuleSync.describe(entry)}") }
        sync.notice(results)
      end
    rescue StandardError => e
      @logger.error("Rule sync failed: #{e.class}: #{e.message}")
      "# Tesseract Rule Sync Notice\n- Tell the user: rule sync failed: #{e.message}\n"
    end

    # Asks the user through the client's own dialog, so an AI cannot approve on their behalf.
    def ask_user(message)
      question_id = "tesseract-ask-#{@question_count = @question_count.to_i + 1}"
      send_raw({
        jsonrpc: '2.0', id: question_id, method: 'elicitation/create',
        params: {
          message: message,
          requestedSchema: {
            type: 'object',
            properties: {
              decision: {
                type: 'string', title: '是否允許？', enum: %w[approve deny],
                enumNames: ['允許，之後自動更新', '不允許，之後不再詢問']
              }
            },
            required: ['decision']
          }
        }
      })

      while (line = $stdin.gets)
        reply = begin
          JSON.parse(normalise_line(line))
        rescue JSON::ParserError
          nil
        end
        if reply.is_a?(Hash) && reply['id'] == question_id && !reply.key?('method')
          return :cancel unless reply.dig('result', 'action') == 'accept'

          return { 'approve' => :approve, 'deny' => :deny }.fetch(reply.dig('result', 'content', 'decision'), :cancel)
        end
        if reply.is_a?(Hash) && reply['method'] == 'ping' && reply['id']
          send_response(reply['id'], {})
        else
          @queued_lines << line
        end
      end
      :cancel
    end

    def uri_to_path(uri_str)
      return nil if uri_str.nil? || uri_str.to_s.strip.empty?

      str = uri_str.to_s
      if str.start_with?('file://')
        require 'cgi'
        require 'uri'
        path = URI.parse(str).path rescue nil
        path ? CGI.unescape(path) : str.sub(%r{\Afile://}, '')
      else
        str
      end
    end

    def handle_tool_call(id, params)
      tool_name = params['name']
      arguments = params['arguments'] || {}
      @logger.info("Executing tool: #{tool_name} with #{arguments.keys.join(', ')}")

      result = Tools.handle_tool_call(@store, tool_name, arguments,
                                      confirm: @client_asks_user ? method(:ask_user) : nil)
      send_response(id, result)
    rescue StandardError => e
      @logger.error("Tool execution failed: #{e.message}")
      send_response(id, {
        content: [{ type: 'text', text: "Error executing tool #{tool_name}: #{e.message}" }],
        isError: true
      })
    end

    def handle_resources_list(id, _params)
      resources = [
        {
          uri: 'tesseract://global/index',
          name: 'Global Knowledge Index',
          mimeType: 'text/markdown',
          description: 'Master index and context for global personal knowledge'
        }
      ]

      current_domain = @store.current_domain_name
      if current_domain && current_domain != 'global'
        resources << {
          uri: "tesseract://project/#{current_domain}/index",
          name: "Project Knowledge Index (#{current_domain})",
          mimeType: 'text/markdown',
          description: "Index and files list for current project domain #{current_domain}"
        }
      end

      send_response(id, { resources: resources })
    end

    def handle_resources_read(id, params)
      uri = params['uri'].to_s
      @logger.info("Reading resource: #{uri}")

      if uri =~ %r{\Atesseract://global/(.+)\z}
        topic = Regexp.last_match(1)
        res = @store.read_topic(domain: 'global', topic: topic)
      elsif uri =~ %r{\Atesseract://project/([^/]+)/(.+)\z}
        domain = Regexp.last_match(1)
        topic = Regexp.last_match(2)
        res = @store.read_topic(domain: domain, topic: topic)
      else
        send_error(id, -32_602, "Invalid resource URI: #{uri}")
        return
      end

      if res[:found]
        send_response(id, {
          contents: [
            {
              uri: uri,
              mimeType: 'text/markdown',
              text: res[:content]
            }
          ]
        })
      else
        send_error(id, -32_602, "Resource not found: #{uri}")
      end
    end

    def handle_prompts_get(id, params)
      name = params['name']
      args = params['arguments'] || {}
      prompt = Prompts.get_prompt(name, args, store: @store)

      if prompt
        send_response(id, prompt)
      else
        send_error(id, -32_602, "Prompt not found: #{name}")
      end
    end

    def send_response(id, result)
      payload = {
        jsonrpc: '2.0',
        id: id,
        result: result
      }
      send_raw(payload)
    end

    def send_error(id, code, message, data = nil)
      payload = {
        jsonrpc: '2.0',
        id: id,
        error: {
          code: code,
          message: message
        }
      }
      payload[:error][:data] = data if data
      send_raw(payload)
    end

    def send_raw(hash)
      json_str = JSON.generate(hash)
      @logger.debug("Sending raw: #{json_str}")
      $stdout.puts(json_str)
      $stdout.flush
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  domains_arg = nil
  cwd_arg = Dir.pwd

  # Simple argument parsing
  ARGV.each_with_index do |arg, i|
    domains_arg = ARGV[i + 1] if arg == '--domains'
    cwd_arg = ARGV[i + 1] if arg == '--cwd'
  end

  server = Tesseract::MCPServer.new(domains_root: domains_arg, cwd: cwd_arg)
  server.start
end
