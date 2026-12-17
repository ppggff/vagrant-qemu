require 'log4r'
require 'childprocess'
require 'open3'
require 'securerandom'
require 'yaml'

require "vagrant/util/busy"
require 'vagrant/util/io'
require "vagrant/util/safe_chdir"
require "vagrant/util/subprocess"
require "vagrant/util/which"

require_relative "plugin"
require_relative "network"
require_relative "version"
require_relative "util/process_identity"

module VagrantPlugins
  module QEMU
    class Driver
      # Seconds to wait for QEMU to exit after SIGTERM before SIGKILL.
      TERM_TIMEOUT = 10
      # Seconds to wait after SIGKILL; a large guest's memory takes time to
      # release.
      KILL_TIMEOUT = 10
      # The exit marker. QEMU deletes qemu.pid before its process ends. If
      # QEMU still runs after halt, halt writes this file next to qemu.pid,
      # so the next vagrant command knows that the VM still runs.
      EXIT_MARKER = "qemu.exiting"

      # @return [String] VM ID
      attr_reader :vm_id
      attr_reader :data_dir
      attr_reader :tmp_dir
      attr_reader :attached_drives
      # @return [Integer, nil] Runtime SSH port (may differ from config after collision correction)
      attr_reader :ssh_port

      def initialize(id, dir, tmp)
        @vm_id = id
        @data_dir = dir
        @tmp_dir = tmp.join("vagrant-qemu")
        @attached_drives = {disk: [], floppy: [], dvd: []}
        @ssh_port = nil
        @logger = Log4r::Logger.new("vagrant_qemu::driver")
      end

      def get_current_state
        case
        when running?
          :running
        when created?
          :stopped
        else
          :not_created
        end
      end

      def delete
        if created?
          sockets = socket_paths(runtime_dir)
          id_dir = @data_dir.join(@vm_id)
          FileUtils.rm_rf(id_dir)
          id_tmp_dir = @tmp_dir.join(@vm_id)
          FileUtils.rm_rf(id_tmp_dir)

          # Sockets recorded under another VAGRANT_HOME's tmp dir.
          sockets.each do |path|
            FileUtils.rm_f(path)
            begin
              Dir.rmdir(File.dirname(path))
            rescue SystemCallError
              # Not empty, or already removed with id_tmp_dir.
            end
          end
        end
      end

      def start(options)
        if !running?
          id_dir = @data_dir.join(@vm_id)

          image_path = Array.new
          image_count = id_dir.glob("linked-box*.img").count
          for i in 0..image_count-1 do
            suffix_index = i > 0 ? "-#{i}" : ''
            image_path.append(id_dir.join("linked-box#{suffix_index}.img").to_s)
          end

          id_tmp_dir = @tmp_dir.join(@vm_id)
          FileUtils.mkdir_p(id_tmp_dir)
          remove_legacy_runtime_files
          FileUtils.mkdir_p(run_dir)

          monitor_socket = id_tmp_dir.join("qemu_socket").to_s if options[:control_port].nil?
          serial_socket = id_tmp_dir.join("qemu_socket_serial").to_s if options[:debug_port].nil?

          # Persist only the runtime state we need to read back later. The
          # socket paths are recorded so that commands run under another
          # VAGRANT_HOME still reach the sockets this launch created.
          persisted_state = {
            :ssh_port => options[:ssh_port],
            :control_port => options[:control_port],
            :debug_port => options[:debug_port],
            :monitor_socket => monitor_socket,
            :serial_socket => serial_socket,
            :plugin_version => VERSION,
          }
          File.write(run_dir.join("options.yml"), persisted_state.to_yaml)

          control_socket = ""
          if !options[:control_port].nil?
            control_socket = "port=#{options[:control_port]},host=localhost,ipv4=on"
          else
            control_socket = "path=#{monitor_socket}"
          end

          debug_socket = ""
          if !options[:debug_port].nil?
            debug_socket = "port=#{options[:debug_port]},host=localhost,ipv4=on"
          else
            debug_socket = "path=#{serial_socket}"
          end

          cmd = []
          if options[:qemu_bin].nil?
            cmd += %W(qemu-system-#{options[:arch]})
          else
            if options[:qemu_bin].kind_of?(Array)
              cmd += options[:qemu_bin]
            else
              cmd += %W(#{options[:qemu_bin]})
            end
          end

          # Validate that the QEMU binary exists
          qemu_binary = cmd.first
          if !Vagrant::Util::Which.which(qemu_binary) && !File.executable?(qemu_binary)
            raise Errors::QemuBinaryNotFound, binary: qemu_binary
          end

          # basic
          cmd += %W(-machine #{options[:machine]}) if !options[:machine].nil?
          cmd += %W(-cpu #{options[:cpu]}) if !options[:cpu].nil?
          cmd += %W(-smp #{options[:smp]}) if !options[:smp].nil?
          cmd += %W(-m #{options[:memory]}) if !options[:memory].nil?

          # network
          launch_prefix = []
          if !options[:net_device].nil?
            private_networks = options[:private_networks] || []
            use_advanced = options[:advanced_network] && !private_networks.empty?

            if use_advanced
              # Dual-NIC: NIC 0 = user-mode (SSH + port forwarding), NIC 1 = advanced backend
              pn = private_networks.first
              mac0, mac1 = Network.nic_macs(@vm_id, pn)

              # NIC 0: user-mode
              cmd += %W(-device #{options[:net_device]},netdev=net0,mac=#{mac0})
              hostfwd = "hostfwd=tcp::#{options[:ssh_port]}-:22"
              options[:ports].each do |v|
                hostfwd += ",hostfwd=#{v}"
              end
              extra_netdev = ""
              if !options[:extra_netdev_args].nil?
                extra_netdev = ",#{options[:extra_netdev_args]}"
              end
              cmd += %W(-netdev user,id=net0,#{hostfwd}#{extra_netdev})

              # NIC 1: platform-specific backend
              # (the static-IP cloud-init seed is built and attached by the
              # CloudInitNetwork action, not here)
              backend = Network.backend_for(options[:net_mode])
              backend.preflight!(options, qemu_binary)
              cmd += %W(-device #{options[:net_device]},netdev=net1,mac=#{mac1})
              cmd += backend.build_netdev_args("net1", options)
              # launch_prefix is applied under the same gate as build_netdev_args
              # (empty for every backend except socket_vmnet's wrapper route).
              launch_prefix = backend.launch_prefix(options)
            else
              # Single NIC: user-mode only (original behavior, no cloud-init)
              cmd += %W(-device #{options[:net_device]},netdev=net0)

              hostfwd = "hostfwd=tcp::#{options[:ssh_port]}-:22"
              options[:ports].each do |v|
                hostfwd += ",hostfwd=#{v}"
              end
              extra_netdev = ""
              if !options[:extra_netdev_args].nil?
                extra_netdev = ",#{options[:extra_netdev_args]}"
              end
              cmd += %W(-netdev user,id=net0,#{hostfwd}#{extra_netdev})
            end
          end

          # drive
          diskid = 0
          extra_drive_args = ""
          if !options[:extra_drive_args].nil?
            extra_drive_args = ",#{options[:extra_drive_args]}"
          end

          if !options[:drive_interface].nil?
            image_path.each do |img|
              cmd += %W(-drive if=#{options[:drive_interface]},id=disk#{diskid},format=qcow2,file=#{img}#{extra_drive_args})
              diskid += 1
            end
          end
          if options[:arch] == "aarch64" && !options[:firmware_format].nil?
            fm1_path = id_dir.join("edk2-aarch64-code.fd").to_s
            fm2_path = id_dir.join("edk2-arm-vars.fd").to_s
            cmd += %W(-drive if=pflash,format=#{options[:firmware_format]},file=#{fm1_path},readonly=on)
            cmd += %W(-drive if=pflash,format=#{options[:firmware_format]},file=#{fm2_path})
          end

          dvd_index = 1
          @attached_drives[:dvd].each do |disk|
            cmd += %W(-drive file=#{disk[:Path]},index=#{dvd_index},media=cdrom)
            dvd_index += 1
          end
          if !options[:drive_interface].nil?
            @attached_drives[:disk].each do |disk|
              cmd += %W(-drive if=#{options[:drive_interface]},id=disk#{diskid},format=qcow2,file=#{disk[:Path]}#{extra_drive_args})
              diskid += 1
            end
          end

          # control
          pid_file = run_dir.join("qemu.pid").to_s
          cmd += %W(-chardev socket,id=mon0,#{control_socket},server=on,wait=off)
          cmd += %W(-mon chardev=mon0,mode=readline)
          cmd += %W(-chardev socket,id=ser0,#{debug_socket},server=on,wait=off#{serial_log_option(options)})
          cmd += %W(-serial chardev:ser0)
          cmd += %W(-pidfile #{pid_file})
          if !options[:no_daemonize]
            cmd += %W(-daemonize)
          end

          # other default
          cmd += options[:other_default]

          # user-defined
          cmd += options[:extra_qemu_args]

          # socket_vmnet wrapper route: launch qemu under socket_vmnet_client
          # (empty prefix otherwise -> zero difference from the current path).
          cmd = launch_prefix + cmd

          opts = {:detach => options[:no_daemonize]}
          execute(*cmd, **opts)
        end
      end

      def stop(options)
        dir, pid = live_instance
        return if pid.nil?

        started = process_started(pid)
        stop_steps(options, dir, pid, started)
        confirm_exit(dir, pid, started)
      ensure
        remove_runtime_leftovers(dir, pid) if pid
      end

      private

      # Sends the stop requests to QEMU in order: the power button and quit
      # through the monitor, or SIGTERM if the monitor does not answer, and
      # SIGKILL last. Returns when qemu.pid is gone or SIGKILL ended QEMU.
      # If a step raises an error, stop does not wait for the process.
      def stop_steps(options, dir, pid, started)
        opts = with_persisted_monitor(options, dir)
        timeout = options[:graceful_timeout] || 60
        monitor = true

        # 1. ACPI power button (graceful). Only works if a live guest OS is
        #    there to act on it -- e.g. NOT after `systemctl halt`, which leaves
        #    QEMU running with a halted, unresponsive guest.
        unless options[:quit_only]
          monitor = send_monitor(opts, "system_powerdown")
          if monitor
            return unless still_running_after?(timeout)
            @logger.warn("VM did not power down within #{timeout}s; sending 'quit' to QEMU")
          end
        end

        # 2. Powerdown didn't take. Ask QEMU itself to quit: it stops the VM,
        #    flushes and closes the qcow2 images, then exits cleanly. Does not
        #    depend on the guest, only on the monitor being reachable.
        if monitor && send_monitor(opts, "quit")
          return unless still_running_after?(timeout)
          @logger.warn("VM still running after 'quit'; forcing kill")
        else
          # 3. The monitor is unreachable (e.g. its socket was removed), so
          #    there is nothing to wait for: SIGTERM makes QEMU shut down and
          #    close its images like 'quit', without telling the guest.
          @logger.warn("QEMU monitor unreachable; sending SIGTERM")
          return if terminate(pid)
          @logger.warn("VM still running after SIGTERM; forcing kill")
        end

        # 4. Last resort: SIGKILL the QEMU process (no flush/cleanup). If it is
        #    still there, stop here rather than let halt report success or
        #    destroy delete the files of a running QEMU. Only a zombie counts
        #    as gone: one still releasing a large guest's memory no longer
        #    shows its argv to ps, so the identity check cannot tell.
        return if force_kill(pid)
        not_exited(dir, pid, started) if process_exists?(pid) && !zombie?(pid)
      end

      # QEMU unlinks its pidfile on exit, so the file can vanish between any
      # existence check and the read: read it once and treat ENOENT as gone.
      # QEMU creates it mode 0600, so a VM started under sudo leaves one that
      # other users cannot read.
      def read_pid(dir)
        File.read(dir.join("qemu.pid")).to_i
      rescue Errno::ENOENT
        nil
      rescue Errno::EACCES
        raise Errors::PidfileNotReadable, path: dir.join("qemu.pid").to_s
      end

      # Runtime files (qemu.pid, options.yml) live in the project's machine
      # data dir so a cleaned tmp dir or another VAGRANT_HOME cannot hide a
      # running VM. The unix sockets stay in Vagrant's tmp dir: macOS caps
      # socket paths at 104 bytes and project paths can be longer.
      def run_dir
        @data_dir.join(@vm_id, "run")
      end

      # Where each layout keeps qemu.pid, with the ASCII tail of that path to
      # look for in QEMU's command line. 0.3.7 to 0.7.0 used the tmp dir.
      def runtime_layouts
        {
          run_dir => "/#{@vm_id}/run/qemu.pid",
          @tmp_dir.join(@vm_id) => "/vagrant-qemu/#{@vm_id}/qemu.pid",
        }
      end

      # QEMU removes its pidfile and sockets on a clean exit, but not after
      # SIGKILL. An older version's options.yml goes too, so the next start
      # reads only the project-local layout. Nothing is removed while the PID
      # still exists.
      def remove_runtime_leftovers(dir, pid)
        return if process_exists?(pid)
        # Another VAGRANT_HOME holds no machine lock against us and may have
        # started the VM again meanwhile.
        current = read_pid(dir)
        return if current && current != pid
        files = [dir.join("qemu.pid").to_s, dir.join(EXIT_MARKER).to_s, *socket_paths(dir)]
        files << dir.join("options.yml").to_s if dir != run_dir
        FileUtils.rm_f(files)
      end

      # Waits up to KILL_TIMEOUT seconds for the process to end. Returns true
      # if it ended and false if it still exists. A zombie (an ended process
      # that its parent did not clean up) still exists.
      def wait_for_exit(pid)
        (KILL_TIMEOUT * 10).times do
          return true unless process_exists?(pid)
          sleep 0.1
        end
        !process_exists?(pid)
      end

      # Makes sure that QEMU ended after the stop steps. If qemu.pid still
      # contains this PID, the VM still shows as running, so there is nothing
      # to do. That happens only after SIGKILL, and force_kill already
      # waited. Otherwise the process can still run, because QEMU deletes
      # qemu.pid before its process ends. If it still runs after the wait,
      # writes the exit marker and raises QemuDidNotExit.
      def confirm_exit(dir, pid, started)
        return if read_pid(dir) == pid
        return if wait_for_exit(pid) || zombie?(pid)
        not_exited(dir, pid, started)
      end

      # Writes the exit marker and raises QemuDidNotExit. While the marker
      # exists and its process runs, vagrant shows the VM as running, so a
      # later halt or destroy stops QEMU first. The method writes a temporary
      # file and then renames it, so another vagrant command never reads a
      # half-written marker.
      def not_exited(dir, pid, started)
        partial = dir.join("#{EXIT_MARKER}.partial")
        File.write(partial, YAML.dump("pid" => pid, "started" => started))
        File.rename(partial, dir.join(EXIT_MARKER))
        raise Errors::QemuDidNotExit, pid: pid
      end

      # On Windows, returns the creation time (the time when the process
      # started). Returns nil on other hosts. Windows can give the PID of an
      # ended process to a new process, and the creation time tells the two
      # apart. Halt reads it before the first stop step.
      def process_started(pid)
        Util::ProcessIdentity.creation_time(pid) if Gem.win_platform?
      end

      # Finds a QEMU that still runs from an exit marker. Returns
      # [runtime folder, PID], or nil. If the process ended or its PID now
      # belongs to another process, deletes that marker.
      def exiting_instance
        runtime_layouts.each do |dir, token|
          marker = read_exit_marker(dir)
          next if marker.nil?
          pid = marker["pid"]
          return [dir, pid] if pid.is_a?(Integer) && same_process?(pid, token, marker["started"])
          FileUtils.rm_f(dir.join(EXIT_MARKER))
        end
        nil
      end

      # Reads the exit marker. Returns its contents, an empty Hash if the file
      # does not contain a Hash, or nil if the file does not exist. Another
      # vagrant command can delete the file at any time, so a missing file is
      # not an error.
      def read_exit_marker(dir)
        marker = YAML.safe_load(File.read(dir.join(EXIT_MARKER)))
        marker.is_a?(Hash) ? marker : {}
      rescue Errno::ENOENT
        nil
      end

      # Returns true if the PID still belongs to the QEMU of this VM. On Linux
      # and macOS, ps must show the qemu.pid path of this VM in the command
      # line of the process. On Windows, the creation time must be the same
      # as in the marker. If a creation time is not known, the method cannot
      # tell, so it returns true and the marker stays.
      def same_process?(pid, token, started)
        return false unless pid > 0 && process_exists?(pid)
        return owned_by_vm?(pid, token) unless Gem.win_platform?
        now = process_started(pid)
        started.nil? || now.nil? || now == started
      end

      # Unix sockets of the instance whose runtime files are in dir. Versions
      # before the runtime record always used the tmp dir.
      def socket_paths(dir)
        persisted = persisted_options(dir)
        if persisted.is_a?(Hash) && persisted.key?(:monitor_socket)
          return [persisted[:monitor_socket], persisted[:serial_socket]].compact
        end
        [@tmp_dir.join(@vm_id, "qemu_socket").to_s, @tmp_dir.join(@vm_id, "qemu_socket_serial").to_s]
      end

      # 0.3.7 to 0.7.0 kept qemu.pid and options.yml in the tmp dir. Remove
      # them before starting under the project-local layout, unless their PID
      # still exists: a failed identity check alone never justifies deleting
      # files a live process may own.
      def remove_legacy_runtime_files
        dir = @tmp_dir.join(@vm_id)
        pid = read_pid(dir)
        return if pid && pid > 0 && process_exists?(pid)
        FileUtils.rm_f([dir.join("qemu.pid").to_s, dir.join("options.yml").to_s])
      end

      # [runtime dir, PID] of this VM's running QEMU, or nil. Never cached:
      # a reload stops an old-layout VM and starts it under the new one.
      def live_instance
        runtime_layouts.each do |dir, token|
          pid = read_pid(dir)
          next if pid.nil? || pid <= 0 || !process_exists?(pid)
          return [dir, pid] if owned_by_vm?(pid, token)
        end
        exiting_instance
      end

      # EPERM means the process exists but belongs to another user, e.g. a VM
      # started with sudo.
      def process_exists?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      # Guards against a stale pidfile whose PID was reused. Matches only the
      # ASCII tail of the -pidfile argument: ps escapes non-ASCII bytes under
      # the C locale, and argv keeps the launch-time path if the project
      # directory is moved while the VM runs.
      def owned_by_vm?(pid, token)
        out, status = Open3.capture2e("ps", "-ww", "-p", pid.to_s, "-o", "args=")
        return out.b.include?(token.b) if status.success?
        process_exists?(pid)
      rescue SystemCallError
        # No usable ps (e.g. on Windows): keep the kill(0) answer.
        true
      end

      # ps state Z: killed and only waiting for its parent to reap it.
      def zombie?(pid)
        out, status = Open3.capture2e("ps", "-o", "stat=", "-p", pid.to_s)
        status.success? && out.strip.start_with?("Z")
      rescue SystemCallError
        false
      end

      # Prefer the monitor endpoint the VM was actually started with
      # (persisted in options.yml) so halt still works after a Vagrantfile
      # edit or under another VAGRANT_HOME.
      def with_persisted_monitor(options, dir)
        persisted = persisted_options(dir)
        return options unless persisted.is_a?(Hash)

        options.merge(persisted.slice(:control_port, :monitor_socket))
      end

      # The live instance's runtime dir; for a stopped VM, the layout that
      # last left an options.yml behind (project-local first).
      def runtime_dir
        live = live_instance
        return live.first if live
        run_dir.join("options.yml").file? ? run_dir : @tmp_dir.join(@vm_id)
      end

      def persisted_options(dir = runtime_dir)
        # safe_load + File.read (not safe_load_file) so older Psych works too
        YAML.safe_load(File.read(dir.join("options.yml")), permitted_classes: [Symbol])
      rescue StandardError
        nil
      end

      # Send a single QEMU monitor command over the control channel (TCP
      # control_port if set, else the unix monitor socket). Best-effort: the
      # socket may already be gone (e.g. QEMU exited from a prior command), so
      # connection errors are swallowed. Returns whether the command was
      # written; a reply cut short after that still counts as delivered.
      # Drain replies until EOF with a deadline: immediately closing both
      # halves can discard the command on QEMU's hangup event, while an
      # unbounded read can bypass every shutdown timeout below.
      def send_monitor(options, command)
        sent = false
        monitor_timeout = [[options[:graceful_timeout] || 60, 1].max, 5].min
        if !options[:control_port].nil?
          # start binds the TCP monitor with ipv4=on; avoid an IPv6 localhost
          # attempt (and its refused-connection delay on Windows).
          Socket.tcp("127.0.0.1", options[:control_port], connect_timeout: 5) do |sock|
            sock.print "#{command}\n"
            sent = true
            sock.close_write
            drain_monitor(sock, monitor_timeout)
          end
        else
          unix_socket_path = options[:monitor_socket] || @tmp_dir.join(@vm_id).join("qemu_socket").to_s
          Socket.unix(unix_socket_path) do |sock|
            sock.print "#{command}\n"
            sent = true
            sock.close_write
            drain_monitor(sock, monitor_timeout)
          end
        end
        sent
      rescue => e
        @logger.debug("monitor command '#{command}' failed: #{e}") if @logger
        sent
      end

      def drain_monitor(sock, timeout)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        loop do
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0 || !IO.select([sock], nil, nil, remaining)
          break if sock.read_nonblock(4096, exception: false).nil?
        end
      end

      # Poll for up to `timeout` seconds. Return false as soon as the VM has
      # stopped; return true if it is still running when the timeout elapses.
      def still_running_after?(timeout)
        timeout.times do
          return false unless running?
          sleep 1
        end
        running?
      end

      # True once QEMU is gone; false while it still runs or where SIGTERM is
      # not supported (e.g. Windows), leaving SIGKILL to the caller.
      def terminate(pid)
        return true if pid.nil? || pid <= 0
        Process.kill("TERM", pid)
        !still_running_after?(TERM_TIMEOUT)
      rescue Errno::ESRCH
        true
      rescue Errno::EPERM
        raise Errors::QemuProcessNotOwned, pid: pid
      rescue SystemCallError, ArgumentError
        false
      end

      # True once the process is gone.
      def force_kill(pid)
        return true if pid.nil? || pid <= 0

        begin
          Process.kill("KILL", pid)
        rescue Errno::ESRCH
          # Process already gone
        rescue Errno::EPERM
          raise Errors::QemuProcessNotOwned, pid: pid
        end

        # SIGKILL does not stop the process at once. Callers read the VM
        # state right after stop, so wait here for the process to end.
        wait_for_exit(pid)
      end

      public

      # Prefer the endpoint used at launch, even if the Vagrantfile changed.
      # Older instances did not persist debug_port, so use their configuration.
      def serial_endpoint(default_port = nil)
        return nil if @vm_id.nil?

        options = persisted_options
        options = {} unless options.is_a?(Hash)
        port = default_port
        port = options[:debug_port] if options.key?(:debug_port)

        if port.nil?
          path = options[:serial_socket] || @tmp_dir.join(@vm_id, "qemu_socket_serial").to_s
          { type: :unix, path: path }
        else
          { type: :tcp, host: "127.0.0.1", port: port }
        end
      end

      def get_ssh_port(default_port)
        options = persisted_options
        port = default_port
        port = options[:ssh_port] if options.is_a?(Hash) && options.key?(:ssh_port)

        @ssh_port = port
      end

      def import(options)
        new_id = "vq_" + SecureRandom.urlsafe_base64(8)

        # Make dir
        id_dir = @data_dir.join(new_id)
        FileUtils.mkdir_p(id_dir)
        id_tmp_dir = @tmp_dir.join(new_id)
        FileUtils.mkdir_p(id_tmp_dir)

        # Prepare firmware
        if options[:arch] == "aarch64" && !options[:firmware_format].nil?
          execute("cp", options[:qemu_dir].join("edk2-aarch64-code.fd").to_s, id_dir.join("edk2-aarch64-code.fd").to_s)
          execute("cp", options[:qemu_dir].join("edk2-arm-vars.fd").to_s, id_dir.join("edk2-arm-vars.fd").to_s)
          execute("chmod", "644", id_dir.join("edk2-arm-vars.fd").to_s)
        end

        # Create image
        options[:image_path].each_with_index do |img, i|
          suffix_index = i > 0 ? "-#{i}" : ''

          linked_image = id_dir.join("linked-box#{suffix_index}.img").to_s
          args = ["create", "-f", "qcow2", "-F", "qcow2", "-b", img.to_s]

          if !options[:extra_image_opts].nil?
            options[:extra_image_opts].each do |opt|
              args.push("-o")
              args.push(opt)
            end
          end

          args.push(linked_image)

          if i == 0
            if !options[:disk_resize].nil?
              args.push(options[:disk_resize])
            end
          end

          execute("qemu-img",  *args)
        end

        server = {
          :id => new_id,
        }
      end

      def created?
        result = @data_dir.join(@vm_id).directory?
      end

      def running?
        !live_instance.nil?
      end

      def execute(*cmd, **opts, &block)
        result = nil
        interrupted = false

        if opts && opts[:detach]
          # give it some time to startup
          timeout = 5

          # edit version of "Subprocess.execute" for detach
          workdir = Dir.pwd
          process = ChildProcess.build(*cmd)

          stdout, stdout_writer = ::IO.pipe
          stderr, stderr_writer = ::IO.pipe
          process.io.stdout = stdout_writer
          process.io.stderr = stderr_writer

          process.leader = true
          process.detach = true

          ::Vagrant::Util::SafeChdir.safe_chdir(workdir) do
            process.start
          end

          if RUBY_PLATFORM != "java"
            stdout_writer.close
            stderr_writer.close
          end

          io_data = { stdout: "", stderr: "" }
          start_time = Time.now.to_i
          open_readers = [stdout, stderr]

          while true
            results = ::IO.select(open_readers, nil, nil, 0.1)
            results ||= []
            readers = results[0]

            # Check if we have exceeded our timeout
            break if (Time.now.to_i - start_time) > timeout

            if readers && !readers.empty?
              readers.each do |r|
                data = ::Vagrant::Util::IO.read_until_block(r)
                next if data.empty?

                io_name = r == stdout ? :stdout : :stderr
                io_data[io_name] += data
              end
            end

            break if process.exited?
          end

          if RUBY_PLATFORM == "java"
            stdout_writer.close
            stderr_writer.close
          end

          exit_code = process.exited? ? process.exit_code : 0
          result = ::Vagrant::Util::Subprocess::Result.new(exit_code, io_data[:stdout], io_data[:stderr])
        else
          # Append in the options for subprocess
          cmd << { notify: [:stdout, :stderr, :stdin] }

          interrupted  = false
          int_callback = ->{ interrupted = true }
          result = ::Vagrant::Util::Busy.busy(int_callback) do
            ::Vagrant::Util::Subprocess.execute(*cmd, &block)
          end
        end

        result.stderr.gsub!("\r\n", "\n")
        result.stdout.gsub!("\r\n", "\n")

        if result.exit_code != 0 && !interrupted
          raise Errors::ExecuteError,
            command: cmd.inspect,
            stderr: result.stderr,
            stdout: result.stdout
        end

        if opts
          if opts[:with_stderr]
            return result.stdout + " " + result.stderr
          else
            return result.stdout
          end
        end
      end

      # Vagrant's Disk middleware always passes the *complete* current disk
      # list and re-runs on every action_start (including a same-process
      # reload, which reuses this Driver instance) -- so attach_disk/attach_dvd
      # must be rebuilt from a clean slate each time, not accumulated across calls.
      def reset_attached_drives!
        @attached_drives = {disk: [], floppy: [], dvd: []}
      end

      def attach_dvd(disk)
        @attached_drives[:dvd] << disk
      end

      def attach_disk(disk)
        @attached_drives[:disk] << disk
      end

      def disk_dir
          @data_dir.join(@vm_id)
      end

      # Ordered paths of the box's disk overlays, reconstructed by index to
      # match start/import (glob only counts; names rebuild by index so a
      # two-digit suffix can't sort ahead of a single digit).
      def box_disk_paths
        id_dir = disk_dir
        count = id_dir.glob("linked-box*.img").count
        (0...count).map do |i|
          suffix = i > 0 ? "-#{i}" : ""
          id_dir.join("linked-box#{suffix}.img")
        end
      end

      # Flatten a box disk overlay into a standalone qcow2 at dst. convert reads
      # the whole backing chain and writes a fresh file, so the source overlay
      # (the live VM disk) is never modified.
      def convert_box_disk(src, dst)
        execute("qemu-img", "convert", "-O", "qcow2", src.to_s, dst.to_s)
      end

      private

      # QEMU splits the chardev option list at each comma and reads ",," as
      # one comma.
      def serial_log_option(options)
        path = options[:serial_log_file]
        return "" unless path
        FileUtils.mkdir_p(File.dirname(path))
        ",logfile=#{path.gsub(",", ",,")},logappend=on"
      end
    end
  end
end
