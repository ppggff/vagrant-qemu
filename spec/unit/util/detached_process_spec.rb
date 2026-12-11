require "spec_helper"
require "fiddle"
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

  describe ".spawn when Windows refuses the start" do
    let(:kernel32) { double("kernel32") }

    before do
      VagrantPlugins::QEMU::Plugin.setup_i18n
      allow(described_class).to receive(:kernel32).and_return(kernel32)
      allow(kernel32).to receive(:CreateFileW).and_return(100, 101, 102)
      allow(kernel32).to receive(:InitializeProcThreadAttributeList) do |list, _count, _flags, size|
        size.replace([64].pack("J"))
        list.nil? ? 0 : 1
      end
      allow(kernel32).to receive(:UpdateProcThreadAttribute).and_return(1)
      allow(kernel32).to receive(:DeleteProcThreadAttributeList)
      allow(kernel32).to receive(:CloseHandle).and_return(1)
      allow(kernel32).to receive(:CreateProcessW).and_return(0)
      # ERROR_PATH_NOT_FOUND. SystemCallError reads 3 as ESRCH.
      allow(described_class).to receive(:last_error).and_return(3)
    end

    it "raises a ConfigError with the Windows error code and closes the handles" do
      expect { described_class.spawn(["C:/missing/qemu-system-x86_64.exe"], stdout: "out.log", stderr: "err.log") }
        .to raise_error(VagrantPlugins::QEMU::Errors::ConfigError, /CreateProcessW C:\/missing\/qemu-system-x86_64.exe failed: Windows error 3/)
      expect(kernel32).to have_received(:CloseHandle).exactly(3).times
      expect(kernel32).to have_received(:DeleteProcThreadAttributeList).once
    end
  end

  describe ".spawn" do
    # The child prints its console window handle (0 if it has no console)
    # and its first argument. Then it waits 60 seconds.
    let(:probe) do
      <<~'RUBY'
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
    end

    let(:launcher) do
      <<~RUBY
        require "vagrant-qemu/util/detached_process"
        argv = [RbConfig.ruby, "-e", ARGV[1], "a \\"quoted\\" arg"]
        puts VagrantPlugins::QEMU::Util::DetachedProcess.spawn(argv, stdout: ARGV[0], stderr: ARGV[0])
      RUBY
    end

    around do |example|
      Dir.mktmpdir do |dir|
        @log = File.join(dir, "child.log")
        example.run
      end
    end

    before { skip "native Windows process creation" unless Vagrant::Util::Platform.windows? }

    after { stop_child(@pid) if @pid }

    def stop_child(pid)
      Process.kill("KILL", pid)
      Timeout.timeout(10) { loop { Process.kill(0, pid); sleep 0.1 } }
    rescue Errno::ESRCH
    end

    def wait_for_child_output
      deadline = Time.now + 20
      sleep 0.2 until File.read(@log).include?("console=") || Time.now > deadline
    end

    it "starts a console-free child that outlives its caller and holds none of its pipes" do
      library = File.expand_path("../../../lib", __dir__)
      # The test reads the output of the launcher until the pipe closes, as a
      # program that runs Vagrant does. If the child got that pipe, the pipe
      # closes only when the child ends, 60 seconds later.
      output, status = Timeout.timeout(20) { Open3.capture2(RbConfig.ruby, "-I", library, "-e", launcher, @log, probe) }
      expect(status).to be_success
      @pid = Integer(output.strip)
      wait_for_child_output
      expect(File.read(@log)).to include("console=0 quoted=a \"quoted\" arg")
      expect(Process.kill(0, @pid)).to eq(1)
    end
  end
end
