require "minitest/autorun"
require "tmpdir"
require "json"
require_relative "../lib/hidden_process"

class HiddenProcessTest < Minitest::Test
  def test_wait_exit_status_and_argument_quoting_without_a_shell
    Dir.mktmpdir("hidden-process") do |dir|
      output = File.join(dir, "arguments.json")
      arguments = ['space here', 'quote"inside', 'C:\\trailing\\', '', '$(never-execute)', 'áéç']
      code = 'require "json"; File.write(ARGV.shift, JSON.generate(ARGV)); exit 7'
      result = HiddenProcess.start(RbConfig.ruby, "-e", code, output, *arguments, wait: true)
      assert_equal 7, result
      assert_equal arguments, JSON.parse(File.read(output))
    end
  end

  def test_missing_program_reports_an_error
    assert_raises(SystemCallError) { HiddenProcess.start("Z:/sesuite-missing-test-program.exe", wait: true) }
  end
end
