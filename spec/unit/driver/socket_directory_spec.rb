require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "unix socket paths" do
  let(:vm_id) { "vq_sockets1" }

  before { VagrantPlugins::QEMU::Plugin.setup_i18n }

  around(:each) do |example|
    with_temp_dir do |dir|
      @dir = dir
      @data_dir = dir.join("data")
      FileUtils.mkdir_p(@data_dir.join(vm_id))
      FileUtils.touch(@data_dir.join(vm_id, "linked-box.img"))
      example.run
    end
  end

  # The short folder is outside the temporary folder. rm_rf removes a link
  # and not its target.
  after do
    FileUtils.rm_rf(@driver.send(:short_socket_dir).to_s) if @driver
  end

  let(:options) do
    {
      ssh_port: 50022, arch: "x86_64", machine: nil, cpu: nil, smp: nil, memory: nil,
      net_device: nil, drive_interface: "virtio", qemu_bin: nil, extra_qemu_args: [],
      extra_drive_args: nil, ports: [], control_port: nil, debug_port: nil,
      no_daemonize: false, firmware_format: nil, other_default: [],
    }
  end

  def driver_in(tmp_base)
    @driver = described_class.new(vm_id, @data_dir, tmp_base)
    allow(@driver).to receive(:execute) do |*cmd, **_opts|
      @captured_cmd = cmd
      ""
    end
    allow(@driver).to receive(:running?).and_return(false)
    allow(Vagrant::Util::Which).to receive(:which).and_return("/usr/bin/qemu-system-x86_64")
    @driver
  end

  def persisted
    YAML.safe_load(File.read(@data_dir.join(vm_id, "run", "options.yml")), permitted_classes: [Symbol])
  end

  it "moves the sockets to a short private folder when the tmp dir is long" do
    driver_in(@dir.join("y" * 150)).start(options)
    sockets = persisted.values_at(:monitor_socket, :serial_socket)

    expect(sockets).to all(satisfy { |path| path.bytesize <= described_class::SOCKET_PATH_MAX })
    expect(sockets.map { |path| File.dirname(path) }.uniq).to eq [@driver.send(:short_socket_dir).to_s]
    expect(@captured_cmd).to include("socket,id=mon0,path=#{sockets[0]},server=on,wait=off",
                                     "socket,id=ser0,path=#{sockets[1]},server=on,wait=off")
    unless Vagrant::Util::Platform.windows?
      expect(File.stat(File.dirname(sockets.first)).mode & 0777).to eq 0700
    end
  end

  it "keeps the sockets in the tmp dir when the paths fit" do
    # A temp folder on macOS or Windows is too long for the real limit.
    stub_const("VagrantPlugins::QEMU::Driver::SOCKET_PATH_MAX", 4096)
    driver_in(@dir.join("tmp")).start(options)
    expect(persisted[:monitor_socket]).to eq @dir.join("tmp", "vagrant-qemu", vm_id, "qemu_socket").to_s
    expect(persisted[:serial_socket]).to eq @dir.join("tmp", "vagrant-qemu", vm_id, "qemu_socket_serial").to_s
  end

  it "keeps a monitor socket that fits when the serial port uses TCP" do
    monitor = @dir.join("tmp", "vagrant-qemu", vm_id, "qemu_socket").to_s
    # The longer serial path does not fit, but the launch does not use it.
    stub_const("VagrantPlugins::QEMU::Driver::SOCKET_PATH_MAX", monitor.bytesize)
    driver_in(@dir.join("tmp")).start(options.merge(debug_port: 33334))
    expect(persisted.values_at(:monitor_socket, :serial_socket)).to eq [monitor, nil]
    expect(File.exist?(@driver.send(:short_socket_dir).to_s)).to be false
  end

  it "makes no socket folder when the monitor and the serial port use TCP" do
    driver_in(@dir.join("y" * 150)).start(options.merge(control_port: 33333, debug_port: 33334))
    expect(File.exist?(@driver.send(:short_socket_dir).to_s)).to be false
  end

  context "with an existing short folder" do
    before { skip "POSIX ownership and modes" if Vagrant::Util::Platform.windows? }

    it "refuses a symbolic link" do
      driver = driver_in(@dir.join("y" * 150))
      File.symlink(@dir.to_s, driver.send(:short_socket_dir).to_s)
      expect { driver.start(options) }.to raise_error(VagrantPlugins::QEMU::Errors::ConfigError, /Unsafe socket directory/)
    end

    it "refuses a folder that the group can write" do
      driver = driver_in(@dir.join("y" * 150))
      Dir.mkdir(driver.send(:short_socket_dir).to_s)
      File.chmod(0770, driver.send(:short_socket_dir).to_s)
      expect { driver.start(options) }.to raise_error(VagrantPlugins::QEMU::Errors::ConfigError, /Unsafe socket directory/)
    end
  end

  it "removes the short folder with the VM" do
    driver = driver_in(@dir.join("y" * 150))
    driver.start(options)
    persisted.values_at(:monitor_socket, :serial_socket).each { |path| FileUtils.touch(path) }

    driver.delete

    expect(File.exist?(driver.send(:short_socket_dir).to_s)).to be false
  end

  # An earlier start can record a folder that the current tmp folder does
  # not give, for example a short folder from before a project move.
  context "with sockets that an earlier start recorded" do
    let(:old_dir) { @dir.join("vq-earlier") }

    before do
      run_dir = @data_dir.join(vm_id, "run")
      FileUtils.mkdir_p([old_dir, run_dir])
      sockets = { monitor_socket: old_dir.join("qemu_socket").to_s, serial_socket: old_dir.join("qemu_socket_serial").to_s }
      File.write(run_dir.join("options.yml"), sockets.merge(control_port: nil, debug_port: nil).to_yaml)
      sockets.each_value { |path| FileUtils.touch(path) }
    end

    it "removes the recorded folder at delete" do
      driver_in(@dir.join("y" * 150)).delete
      expect(File.exist?(old_dir.to_s)).to be false
    end

    it "keeps the recorded folder when it still has another file" do
      FileUtils.touch(old_dir.join("other"))
      driver_in(@dir.join("y" * 150)).delete
      expect(Dir.children(old_dir.to_s)).to eq ["other"]
    end
  end
end
