require "spec_helper"
require "open3"
require "timeout"
require "vagrant-qemu/util/detached_process"

describe VagrantPlugins::QEMU::Util::DetachedProcess do
  describe ".command_line" do
    it "quotes arguments the way CommandLineToArgvW splits them" do
      argv = ["C:/Program Files/qemu/qemu-system-x86_64.exe", "-name", "plain", "", "a\"b",
              "trailing\\", "C:\\dir with space\\", "back\\\\\"quote"]
      expect(described_class.command_line(argv)).to eq(
        "\"C:/Program Files/qemu/qemu-system-x86_64.exe\" -name plain \"\" \"a\\\"b\" " \
        "trailing\\ \"C:\\dir with space\\\\\" \"back\\\\\\\\\\\"quote\""
      )
    end
  end

  describe ".spawn", :windows_native do
    before { skip "native Windows process creation" unless Vagrant::Util::Platform.windows? }

    it "starts a console-free child that outlives its caller and holds none of its pipes" do
      Dir.mktmpdir do |dir|
        log = File.join(dir, "child.log")
        library = File.expand_path("../../../lib", __dir__)
        probe = <<~'RUBY'
          require "fiddle/import"
          module Probe
            extend Fiddle::Importer
            dlload "kernel32.dll"
            extern "void* GetConsoleWindow()"
          end
          $stdout.sync = true
          puts "console=#{Probe.GetConsoleWindow().to_i} quoted=#{ARGV[0]}"
          sleep 60
        RUBY
        launcher = <<~RUBY
          require "vagrant-qemu/util/detached_process"
          argv = [RbConfig.ruby, "-e", ARGV[1], "a \\"quoted\\" arg"]
          puts VagrantPlugins::QEMU::Util::DetachedProcess.spawn(argv, stdout: ARGV[0], stderr: ARGV[0])
        RUBY
        # The caller reads a pipe until EOF, as vmlab reads Vagrant. An inherited
        # pipe in the long-lived child would hold that EOF for 60 seconds.
        output, status = Timeout.timeout(20) { Open3.capture2(RbConfig.ruby, "-I", library, "-e", launcher, log, probe) }
        expect(status).to be_success
        pid = Integer(output.strip)
        begin
          deadline = Time.now + 20
          sleep 0.2 until File.read(log).include?("console=") || Time.now > deadline
          expect(File.read(log)).to include("console=0 quoted=a \"quoted\" arg")
          expect(Process.kill(0, pid)).to eq(1)
        ensure
          begin
            Process.kill("KILL", pid)
            Timeout.timeout(10) { loop { Process.kill(0, pid); sleep 0.1 } }
          rescue Errno::ESRCH
          end
        end
      end
    end
  end
end
