require_relative "util/detached_process"
require_relative "util/windows_process"

module VagrantPlugins
  module QEMU
    # Windows-only parts of the Driver. The Driver prepends this module, so
    # each method here replaces the Driver method with the same name and
    # calls it with super on other hosts.
    module DriverWindows
      START_WAIT = 5

      def execute(*cmd, **opts, &block)
        return spawn_detached(cmd) if opts[:detach] && Vagrant::Util::Platform.windows?
        super
      end

      private

      # On Windows, Process.kill(0, pid) also returns true for a process that
      # ended while another program still holds a handle to it.
      def process_exists?(pid)
        return Util::WindowsProcess.running?(pid) if Vagrant::Util::Platform.windows?
        super
      end

      # QEMU cannot daemonize on Windows.
      def detach?(options)
        options[:no_daemonize] || Vagrant::Util::Platform.windows?
      end

      # When a console window closes, Windows ends every process that uses that
      # console, and the guest gets no shutdown. QEMU starts without a console,
      # so it keeps running when the window that ran vagrant up closes.
      #
      # QEMU writes qemu.pid before it opens the disks, so it can still fail
      # after that. The wait gives it START_WAIT seconds to fail, as the
      # ChildProcess path does on the other hosts. With a qemu_bin launcher,
      # QEMU is the process in qemu.pid, not the process that this method
      # started.
      def spawn_detached(cmd)
        FileUtils.rm_f(run_dir.join("qemu.pid"))
        stdout = run_dir.join("qemu.stdout.log").to_s
        stderr = run_dir.join("qemu.stderr.log").to_s
        pid = Util::DetachedProcess.spawn(cmd, stdout: stdout, stderr: stderr)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_WAIT
        sleep 0.1 while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline && waiting_for_qemu?(pid)
        return "" if process_exists?(pid) || qemu_started?
        raise Errors::ExecuteError, command: cmd.inspect, stderr: File.read(stderr), stdout: File.read(stdout)
      end

      def waiting_for_qemu?(pid)
        process_exists?(pid) || !qemu_started?
      end

      def qemu_started?
        qemu = read_pid(run_dir).to_i
        qemu > 0 && process_exists?(qemu)
      end
    end
  end
end
