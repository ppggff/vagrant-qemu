require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "detached start on a Windows host" do
  let(:vm_id) { "vq_detached" }
  let(:run_dir) { @data_dir.join(vm_id, "run") }

  around(:each) do |example|
    with_temp_dir do |dir|
      @data_dir = dir.join("data")
      FileUtils.mkdir_p(@data_dir.join(vm_id, "run"))
      @driver = described_class.new(vm_id, @data_dir, dir.join("tmp"))
      example.run
    end
  end

  before do
    VagrantPlugins::QEMU::Plugin.setup_i18n
    allow(Vagrant::Util::Platform).to receive(:windows?).and_return(true)
    stub_const("VagrantPlugins::QEMU::DriverWindows::START_WAIT", 0.5)
  end

  let(:cmd) { ["qemu-system-x86_64.exe", "-pidfile", run_dir.join("qemu.pid").to_s] }

  it "returns when QEMU writes the PID of the detached process" do
    expect(VagrantPlugins::QEMU::Util::DetachedProcess).to receive(:spawn)
      .with(cmd, stdout: run_dir.join("qemu.stdout.log").to_s, stderr: run_dir.join("qemu.stderr.log").to_s) do
        File.write(run_dir.join("qemu.pid"), "4242")
        4242
      end
    allow(@driver).to receive(:process_exists?).with(4242).and_return(true)

    expect(@driver.execute(*cmd, detach: true)).to eq ""
  end

  it "reports the QEMU output when the process ends before it writes its PID" do
    allow(VagrantPlugins::QEMU::Util::DetachedProcess).to receive(:spawn) do |_argv, stdout:, stderr:|
      File.write(stdout, "")
      File.write(stderr, "qemu: could not open disk")
      4242
    end
    allow(@driver).to receive(:process_exists?).with(4242).and_return(false)

    expect { @driver.execute(*cmd, detach: true) }
      .to raise_error(VagrantPlugins::QEMU::Errors::ExecuteError, /could not open disk/)
  end

  it "accepts the QEMU that the pidfile names when a qemu_bin launcher started it" do
    allow(VagrantPlugins::QEMU::Util::DetachedProcess).to receive(:spawn) do
      File.write(run_dir.join("qemu.pid"), "4343")
      4242
    end
    allow(@driver).to receive(:process_exists?).with(4242).and_return(false)
    allow(@driver).to receive(:process_exists?).with(4343).and_return(true)
    expect(@driver).not_to receive(:sleep)

    expect(@driver.execute(*cmd, detach: true)).to eq ""
  end

  it "waits for the pidfile when a qemu_bin launcher ends before QEMU writes it" do
    allow(VagrantPlugins::QEMU::Util::DetachedProcess).to receive(:spawn).and_return(4242)
    allow(@driver).to receive(:process_exists?).with(4242).and_return(false)
    allow(@driver).to receive(:process_exists?).with(4343).and_return(true)
    allow(@driver).to receive(:sleep) { File.write(run_dir.join("qemu.pid"), "4343") }
    expect(@driver).not_to receive(:force_kill)

    expect(@driver.execute(*cmd, detach: true)).to eq ""
    expect(@driver).to have_received(:sleep).once
  end

  it "accepts a qemu_bin launcher that still runs after the wait, as the ChildProcess path does" do
    allow(VagrantPlugins::QEMU::Util::DetachedProcess).to receive(:spawn).and_return(4242)
    allow(@driver).to receive(:process_exists?).with(4242).and_return(true)

    expect(@driver.execute(*cmd, detach: true)).to eq ""
  end

  it "reports the QEMU output when the pidfile names a process that ended" do
    allow(VagrantPlugins::QEMU::Util::DetachedProcess).to receive(:spawn) do |_argv, stdout:, stderr:|
      File.write(stdout, "")
      File.write(stderr, "qemu: crashed")
      File.write(run_dir.join("qemu.pid"), "4343")
      4242
    end
    allow(@driver).to receive(:process_exists?).with(4242).and_return(false)
    allow(@driver).to receive(:process_exists?).with(4343).and_return(false)

    expect { @driver.execute(*cmd, detach: true) }
      .to raise_error(VagrantPlugins::QEMU::Errors::ExecuteError, /crashed/)
  end

  it "starts QEMU detached and without -daemonize" do
    allow(Vagrant::Util::Which).to receive(:which).and_return("qemu-system-x86_64.exe")
    allow(@driver).to receive(:running?).and_return(false)
    launched = nil
    allow(@driver).to receive(:execute) { |*argv, **opts| launched = [argv, opts] }
    FileUtils.touch(@data_dir.join(vm_id, "linked-box.img"))

    # TCP ports, so that no socket path depends on the length of the temp
    # folder of the host.
    @driver.start(ssh_port: 50022, arch: "x86_64", net_device: nil, drive_interface: "virtio", ports: [],
                  control_port: 33333, debug_port: 33334, no_daemonize: false, firmware_format: nil,
                  other_default: [], extra_qemu_args: [])

    expect(launched.first).not_to include("-daemonize")
    expect(launched.last).to eq(detach: true)
  end
end
