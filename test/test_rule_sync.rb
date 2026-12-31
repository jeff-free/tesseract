# frozen_string_literal: true

Encoding.default_external = Encoding::UTF_8

require 'minitest/autorun'
require 'json'
require 'open3'
require 'timeout'
require 'tmpdir'
require_relative '../mcp/cli'

# Every test runs with a throwaway home, vault and project: nothing here may reach real files.
class RuleSyncTestCase < Minitest::Test
  BIN = File.expand_path('../bin', __dir__)

  def setup
    @root = File.realpath(Dir.mktmpdir('tesseract_rules_'))
    @home = mkdir('home')
    @vault = mkdir('home/My Vault')
    @project = mkdir('home/code/app')
    @old_env = ENV.to_h.slice('HOME', 'TESSERACT_DOMAINS')
    ENV['HOME'] = @home
    ENV['TESSERACT_DOMAINS'] = @vault
    mkdir('home/.claude')
    mkdir('home/.gemini')
    write("#{@vault}/_global/rule.md", "# Global\n- be kind\n")
    write("#{@vault}/app/rule.md", "# App\n- run tests\n")
    File.symlink("#{@vault}/app", "#{@project}/tesseract")
  end

  def teardown
    ENV['HOME'] = @old_env['HOME']
    ENV['TESSERACT_DOMAINS'] = @old_env['TESSERACT_DOMAINS']
    FileUtils.remove_entry(@root)
  end

  def mkdir(path) = File.join(@root, path).tap { |dir| FileUtils.mkdir_p(dir) }

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def sync = Tesseract::RuleSync.new(Tesseract::Store.new(domains_root: @vault, cwd: @project))
  def state(results, path) = results.find { |r| r[:target].path.to_s == path }&.fetch(:state)
  def claude = "#{@home}/.claude/CLAUDE.md"
  def gemini = "#{@home}/.gemini/GEMINI.md"
  # Codex gets a copy of the rules; asking for its path also makes it an installed tool.
  def codex = "#{mkdir('home/.codex')}/AGENTS.md"
  def rule_link = "#{@home}/.tesseract_rule.md"
  def agents = "#{@project}/AGENTS.md"
  def claude_local = "#{@project}/CLAUDE.local.md"
  def backups = Dir["#{@home}/.tesseract/backups/*"]
  def git(*args) = Open3.capture2e('git', '-C', @project, *args)

  def snapshot(dir)
    Dir.glob("#{dir}/**/*", File::FNM_DOTMATCH).select { |f| File.file?(f) }.to_h { |f| [f, File.binread(f)] }
  end
end

class TestRuleSyncApproval < RuleSyncTestCase
  def test_nothing_is_written_before_approval
    write(claude, "mine\n")
    results = sync.sync
    assert_equal :pending, state(results, claude)
    assert_equal "mine\n", File.read(claude)
    refute File.exist?(gemini)
    refute File.exist?(agents)
  end

  def test_approved_file_keeps_user_text_and_then_updates_automatically
    original = "# Mine\r\n\r\ntrailing spaces  \nno newline at end"
    write(codex, original)
    assert_equal :updated, state(sync.approve([codex]), codex)
    assert File.binread(codex).start_with?(original)
    assert_includes File.read(codex), '- be kind'
    assert_equal original, File.binread(backups.first)

    write("#{@vault}/_global/rule.md", "# Global\n- be brave\n")
    assert_equal :updated, state(sync.sync, codex)
    text = File.read(codex)
    assert_includes text, '- be brave'
    refute_includes text, '- be kind'
    assert_equal 1, text.scan('tesseract-rule-start').size

    before = File.read(codex)
    assert_equal :synced, state(sync.sync, codex)
    assert_equal before, File.read(codex)
  end

  def test_denied_file_is_never_written
    sync.deny([claude])
    assert_equal :denied, state(sync.sync, claude)
    refute File.exist?(claude)
  end

  def test_approval_does_not_carry_over_to_another_vault
    sync.approve([codex])
    other = mkdir('home/other-vault')
    write("#{other}/_global/rule.md", "# Other\n- other rule\n")
    results = Tesseract::RuleSync.new(Tesseract::Store.new(domains_root: other, cwd: @project)).sync
    assert_equal :pending, state(results, codex)
    refute_includes File.read(codex), 'other rule'
  end

  def test_damaged_decision_file_stops_syncing
    sync.approve([codex])
    write("#{@home}/.tesseract/rule-sync.json", '{broken')
    write("#{@vault}/_global/rule.md", "# Global\n- new\n")
    before = File.read(codex)
    assert_raises(RuntimeError) { sync.sync }
    assert_equal before, File.read(codex)
    assert_equal '{broken', File.read("#{@home}/.tesseract/rule-sync.json")
  end

  def test_syncing_never_changes_the_vault
    before = snapshot(@vault)
    Tesseract::Store.new(domains_root: @vault, cwd: @project)
    before = snapshot(@vault) # the store itself adds its index and default skill once
    sync.approve(['all'])
    sync.sync
    assert_equal before, snapshot(@vault)
  end
end

class TestRuleSyncReference < RuleSyncTestCase
  def test_each_tool_gets_the_line_it_can_load_and_the_rules_stay_in_the_vault
    refute File.symlink?(rule_link)
    sync.approve([claude, gemini, codex])
    assert_match(/^@~\/\.tesseract_rule\.md$/, File.read(claude))
    assert_includes File.read(gemini).lines, "@[tesseract_rule](#{rule_link})\n"
    [claude, gemini].each do |file|
      refute_includes File.read(file), '- be kind'
      assert_includes File.read(file), "請先讀取 `#{rule_link}`"
    end
    assert_includes File.read(codex), '- be kind'
    assert_equal "# Global\n- be kind\n", File.read(rule_link)
  end

  def test_new_rules_need_no_change_to_the_local_file
    sync.approve([claude])
    before = File.read(claude)
    write("#{@vault}/_global/rule.md", "# Global\n- be brave\n")
    assert_equal :synced, state(sync.sync, claude)
    assert_equal before, File.read(claude)
    assert_includes File.read(rule_link), '- be brave'
  end

  def test_missing_or_dead_link_is_repaired
    sync.approve([claude])
    before = File.read(claude)
    File.unlink(rule_link)
    assert_equal :updated, state(sync.sync, claude)
    assert_equal "# Global\n- be kind\n", File.read(rule_link)

    File.unlink(rule_link)
    File.symlink("#{@home}/gone/_global/rule.md", rule_link)
    assert_equal :updated, state(sync.sync, claude)
    assert_equal "# Global\n- be kind\n", File.read(rule_link)
    assert_equal before, File.read(claude)
    assert_equal :synced, state(sync.sync, claude)
  end

  def test_checking_or_denying_creates_no_link
    sync.status
    sync.deny([claude])
    sync.sync
    refute File.symlink?(rule_link)
  end
end

class TestRuleSyncProtection < RuleSyncTestCase
  def test_hand_edited_block_is_not_overwritten_unless_asked
    sync.approve([codex])
    edited = File.read(codex).sub('- be kind', '- my edit')
    File.write(codex, edited)
    assert_equal :conflict, state(sync.sync, codex)
    assert_equal edited, File.read(codex)

    assert_equal :updated, state(sync.overwrite([codex]), codex)
    assert_includes File.read(codex), '- be kind'
    assert(backups.any? { |file| File.read(file) == edited })
  end

  def test_incomplete_or_repeated_markers_are_left_alone
    ["<!-- tesseract-rule-start -->\nx\n", "<!-- tesseract-rule-end -->\n",
     "<!-- tesseract-rule-start -->\na\n<!-- tesseract-rule-end -->\n" * 2].each do |text|
      write(claude, text)
      assert_equal :conflict, state(sync.approve([claude]), claude)
      assert_equal text, File.read(claude)
    end
  end

  def test_rules_mentioning_the_markers_do_not_break_the_block
    write("#{@vault}/_global/rule.md", "# G\nuse <!-- tesseract-rule-end --> and \\0 \\1\n")
    sync.approve([codex])
    assert_equal :synced, state(sync.sync, codex)
    assert_equal 1, File.read(codex).scan('<!-- tesseract-rule-end -->').size
    assert_includes File.read(codex), '\\0 \\1'
  end

  def test_untouched_template_never_replaces_synced_rules
    sync.approve(['all'])
    global = File.read(claude)
    project = File.read(agents)
    FileUtils.rm(["#{@vault}/_global/rule.md", "#{@vault}/app/rule.md"]) # not downloaded yet
    results = sync.sync
    assert_equal :no_rules, state(results, claude)
    assert_equal global, File.read(claude)
    assert_equal project, File.read(agents)
  end

  def test_dotfiles_link_is_kept_and_its_file_updated
    dotfile = write("#{@home}/dotfiles/CLAUDE.md", "# dotfiles\n")
    File.symlink(dotfile, claude)
    sync.approve([claude])
    assert_equal dotfile, File.readlink(claude)
    assert File.read(dotfile).start_with?("# dotfiles\n")
    assert_includes File.read(dotfile), '@~/.tesseract_rule.md'
  end

  def test_non_utf8_file_is_left_alone
    File.binwrite(claude, "\xFF\xFEabc")
    assert_equal :error, state(sync.approve([claude]), claude)
    assert_equal "\xFF\xFEabc".b, File.binread(claude)
  end

  def test_write_gives_up_when_the_file_changed_meanwhile
    write(claude, "new\n")
    assert_raises(Tesseract::SafeFile::ConflictError) { Tesseract::SafeFile.write(claude, 'x', expected: "old\n") }
    assert_equal "new\n", File.read(claude)
    assert_empty Dir["#{@home}/.claude/*.tmp"]
  end

  def test_file_permissions_are_kept
    write(claude, "x\n")
    File.chmod(0o600, claude)
    sync.approve([claude])
    assert_equal 0o600, File.stat(claude).mode & 0o777
    assert_equal 0o600, File.stat(backups.first).mode & 0o777
  end
end

class TestRuleSyncMigration < RuleSyncTestCase
  def setup
    super
    @link = "#{@home}/.tesseract_rule.md"
    File.symlink("#{@vault}/_global/rule.md", @link)
  end

  def test_old_include_lines_move_into_the_block
    write(claude, "# Mine\n\n@~/.tesseract_rule.md\n\n# After\n")
    config = write("#{@home}/.gemini/config/GEMINI.md", "# Agy\n@[tesseract_rule](#{@link})\n")
    sync.approve([claude, gemini])

    text = File.read(claude)
    assert text.start_with?("# Mine\n\n<!-- tesseract-rule-start hash=")
    assert text.end_with?("<!-- tesseract-rule-end -->\n\n# After\n")
    assert_equal 1, text.scan(/^@~/).size
    assert_equal "# Agy\n", File.read(config), 'agy would load the rules twice'
    assert_equal "# Global\n- be kind\n", File.read(@link)
  end

  # What the previous version wrote on machines that already ran `tesseract upgrade`.
  def test_full_copy_becomes_a_reference_without_asking_again
    File.unlink(@link)
    sync.approve([claude])
    copy = "> old header\n\n# Global\n- be kind"
    hash = Digest::SHA256.hexdigest(copy)[0, 16]
    write(claude, "# Mine\n\n<!-- tesseract-rule-start hash=#{hash} -->\n#{copy}\n<!-- tesseract-rule-end -->\n\n# After\n")
    File.unlink(@link)

    assert_equal :updated, state(sync.sync, claude)
    text = File.read(claude)
    refute_includes text, '- be kind'
    assert_match(/^@~\/\.tesseract_rule\.md$/, text)
    assert text.start_with?("# Mine\n\n<!--")
    assert text.end_with?("-->\n\n# After\n")
    assert_equal "# Global\n- be kind\n", File.read(@link)
  end

  def test_unused_link_is_removed
    sync.sync
    refute File.symlink?(@link)
  end

  def test_users_own_file_with_that_name_stops_the_sync_and_asks_them_to_check
    write(claude, "# Mine\n")
    sync.approve([claude])
    approved = File.read(claude)
    File.unlink(@link)
    write(@link, 'my own')

    [sync.sync, sync.approve([claude, gemini]), sync.overwrite([claude])].each do |results|
      entry = results.find { |result| result[:target].path.to_s == claude }
      assert_equal :conflict, entry[:state]
      assert_includes entry[:message], @link
      assert_includes entry[:message], '請檢查'
    end
    assert_includes sync.notice(sync.sync), @link
    assert_equal 'my own', File.read(@link)
    assert_equal approved, File.read(claude)
    refute File.exist?(gemini)
    assert_equal :updated, state(sync.approve([codex]), codex), 'tools that get a copy do not need the link'
  end

  def test_file_linked_straight_into_the_vault_becomes_a_real_file
    File.symlink("#{@vault}/_global/rule.md", claude)
    sync.approve([claude])
    refute File.symlink?(claude)
    assert_equal "# Global\n- be kind\n", File.read("#{@vault}/_global/rule.md")
  end

  def test_old_pointer_block_is_replaced_in_place
    write(agents, "# A\n\n<!-- tesseract-rule-start -->\nold\n<!-- tesseract-rule-end -->\n\n# B\n")
    sync.approve([agents])
    text = File.read(agents)
    assert text.start_with?("# A\n\n<!--")
    assert text.end_with?("\n\n# B\n")
    refute_includes text, "\nold\n"
  end

  def test_dead_project_link_is_reported_and_repaired
    File.unlink("#{@project}/tesseract")
    File.symlink("#{@home}/gone/app", "#{@project}/tesseract")
    refute_nil sync.broken_link
    assert_nil state(sync.sync, agents)
    assert_equal "#{@vault}/app", sync.repair_link
    assert_nil sync.broken_link
  end
end

class TestRuleSyncProjectFiles < RuleSyncTestCase
  def test_agents_file_alone_is_enough_without_claude_files
    assert_equal [agents], sync.targets.select { |t| t.scope == :project }.map { |t| t.path.to_s }
    sync.approve([agents])
    assert_includes File.read(agents), '- run tests'
    refute File.exist?(claude_local)
  end

  def test_existing_claude_local_is_appended_to_and_keeps_agents_loaded
    write(agents, "# Shared\n")
    write(claude_local, "# My notes\n")
    sync.approve([claude_local])
    text = File.read(claude_local)
    assert text.start_with?("# My notes\n")
    assert_includes text, "\n@AGENTS.md\n"
    assert_includes text, '- run tests'

    # Once AGENTS.md has the rules, the import already brings them in: no second copy.
    sync.approve([agents])
    sync.sync
    refute_includes File.read(claude_local), '- run tests'
    assert_includes File.read(claude_local), '@AGENTS.md'
    assert_equal :synced, state(sync.sync, claude_local)
  end

  def test_project_claude_file_is_never_deleted_or_changed
    write("#{@project}/CLAUDE.md", "# Team\n")
    sync.approve(['all'])
    assert_equal "# Team\n", File.read("#{@project}/CLAUDE.md")
    assert_includes File.read(claude_local), '- run tests'
    refute_includes File.read(claude_local), '@AGENTS.md'
  end

  def test_team_repo_only_gets_the_private_file_and_git_stays_clean
    git('init', '-q')
    git('remote', 'add', 'origin', 'https://example.invalid/x.git')
    write("#{@project}/.git/info/exclude", 'tesseract')
    sync.approve(['all'])
    refute File.exist?(agents), 'a file teammates see must be named explicitly'
    assert_includes File.read(claude_local), '- run tests'
    assert_empty git('status', '--porcelain').first
  end

  def test_unlinked_project_gets_no_project_files
    File.unlink("#{@project}/tesseract")
    assert(sync.targets.all? { |t| t.scope == :global })
  end
end

class TestInstallerProtection < RuleSyncTestCase
  def installer = Tesseract::MCPInstaller.new('/bin/tesseract-mcp')

  def test_unreadable_configs_are_reported_and_left_alone
    path = "#{@home}/.claude.json"
    ['{"projects": {"a": 1},}', '[]', "{\n// note\n\"a\": 1}", '{"mcpServers": []}'].each do |text|
      write(path, text)
      result = installer.install_claude_code
      refute result[:success], text
      assert_equal text, File.read(path)
    end
  end

  def test_valid_config_keeps_everything_else_and_is_backed_up
    text = '{"url": "https://x.y/*z", "mcpServers": {"other": {"command": "o"}, "tesseract": {"command": "old", "env": {"A": "1"}}}}'
    path = write("#{@home}/.claude.json", text)
    assert installer.install_claude_code[:success]
    data = JSON.parse(File.read(path))
    assert_equal 'https://x.y/*z', data['url']
    assert_equal 'o', data.dig('mcpServers', 'other', 'command')
    assert_equal({ 'command' => '/bin/tesseract-mcp', 'env' => { 'A' => '1' } }, data.dig('mcpServers', 'tesseract'))
    assert_equal text, File.read(backups.first)
    installer.install_claude_code
    assert_equal 1, backups.size
  end

  def test_users_own_skills_are_skipped
    note = write("#{@home}/.claude/skills/tesseract-hyperfold/notes.md", 'mine')
    store = Tesseract::Store.new(domains_root: @vault, cwd: @project)
    result = installer.install_skills(store).find { |r| r[:target] == 'Claude Code' }
    assert result[:skipped]
    assert_equal 'mine', File.read(note)
  end
end

class TestRuleSyncOverMCP < RuleSyncTestCase
  def with_server(capabilities: {})
    Open3.popen3("#{BIN}/tesseract-mcp", chdir: @project) do |stdin, stdout, _stderr, _thread|
      @in = stdin
      @out = stdout
      init = call('initialize', { protocolVersion: '2025-06-18', capabilities: capabilities }, id: 1)
      yield init['result']['instructions']
    end
  end

  def send_line(hash) = @in.puts(JSON.generate({ jsonrpc: '2.0' }.merge(hash)))
  def receive = Timeout.timeout(20) { JSON.parse(@out.gets) }

  def call(method, params, id: 9)
    send_line(id: id, method: method, params: params)
    receive
  end

  def approve(path)
    { name: 'tesseract_sync_project_rules', arguments: { action: 'approve', paths: [path] } }
  end

  def test_pending_files_are_announced_first_then_updated_on_next_start
    codex
    with_server do |instructions|
      assert instructions.start_with?('# Tesseract Rule Sync Notice')
      assert_includes instructions, codex
      refute File.exist?(codex)
      assert_includes call('tools/call', approve(codex)).to_s, '已更新'
    end
    write("#{@vault}/_global/rule.md", "# Global\n- from another device\n")
    with_server { |instructions| assert_includes instructions, 'just refreshed' }
    assert_includes File.read(codex), '- from another device'
  end

  def test_saving_a_rule_updates_approved_files_at_once
    sync.approve([agents])
    with_server do
      call('tools/call', { name: 'tesseract_save_knowledge', arguments: {
             topic: 'rule', domain: 'app', content: "## New\n- brand new rule", summary: 's', append: true
           } })
    end
    assert_includes File.read(agents), '- brand new rule'
    assert_includes File.read(agents), '- run tests'
  end

  def test_client_with_dialogs_asks_the_user_directly
    { 'deny' => false, 'approve' => true }.each do |decision, written|
      with_server(capabilities: { elicitation: {} }) do
        send_line(id: 5, method: 'tools/call', params: approve(claude))
        question = receive
        assert_equal 'elicitation/create', question['method']
        assert_includes question.dig('params', 'message'), claude
        refute File.exist?(claude)
        send_line(id: 6, method: 'tools/list') # arrives while the user is still deciding
        send_line(id: question['id'], result: { action: 'accept', content: { decision: decision } })
        assert_equal [5, 6], [receive['id'], receive['id']]
      end
      assert_equal written, File.exist?(claude)
    end
  end

  def test_dismissed_dialog_changes_nothing
    with_server(capabilities: { elicitation: {} }) do
      send_line(id: 5, method: 'tools/call', params: approve(claude))
      send_line(id: receive['id'], result: { action: 'cancel' })
      assert_includes receive.to_s, '尚未決定'
    end
    assert_equal :pending, state(sync.status, claude)
  end
end

class TestRuleSyncCLI < RuleSyncTestCase
  def run_cli(*args) = Open3.capture2e("#{BIN}/tesseract", *args, chdir: @project, stdin_data: '')

  def test_upgrade_repairs_but_does_not_write_unapproved_rules
    File.unlink("#{@project}/tesseract")
    File.symlink("#{@home}/gone/app", "#{@project}/tesseract")
    out, status = run_cli('upgrade')
    assert status.success?, out
    assert_includes out, '已修復失效的專案連結'
    assert_includes out, '尚未授權'
    refute File.exist?(agents)
    refute File.exist?(claude)

    out, status = run_cli('sync-rules', '--approve', agents)
    assert status.success?, out
    assert_includes File.read(agents), '- run tests'
  end

  def test_saving_a_rule_from_the_terminal_backs_up_and_syncs
    sync.approve([codex])
    out, status = run_cli('save', 'rule', '-d', 'global', '-s', 's', '-c', "# Global\n- be bold\n")
    assert status.success?, out
    assert_includes File.read(codex), '- be bold'
    assert(backups.any? { |file| File.read(file) == "# Global\n- be kind\n" })
  end

  def test_unknown_file_is_rejected
    out, status = run_cli('sync-rules', '--approve', '/etc/hosts')
    refute status.success?
    assert_includes out, '找不到規則檔'
  end
end
