require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "a QEMU that outlives the halt wait" do
  let(:vm_id) { "vq_marker" }
  let(:pid) { 4242 }
  let(:marker) { @run_dir.join("qemu.exiting") }
  let(:not_exited) { VagrantPlugins::QEMU::Errors::QemuDidNotExit }

  around(:each) do |example|
    with_temp_dir do |dir|
      @run_dir = dir.join("data", vm_id, "run")
      FileUtils.mkdir_p(@run_dir)
      @driver = described_class.new(vm_id, dir.join("data"), dir.join("tmp"))
      example.run
    end
  end

  before do
    VagrantPlugins::QEMU::Plugin.setup_i18n
    allow(Gem).to receive(:win_platform?).and_return(false)
    allow(@driver).to receive(:process_exists?).with(pid).and_return(true)
    allow(@driver).to receive(:owned_by_vm?).and_return(true)
    allow(@driver).to receive(:zombie?).with(pid).and_return(false)
    allow(@driver).to receive(:send_monitor).and_return(false)
    allow(@driver).to receive(:sleep)
  end

  # Makes the fake QEMU delete qemu.pid at SIGTERM but keep running.
  def halt_leaves_process
    File.write(@run_dir.join("qemu.pid"), pid.to_s)
    allow(@driver).to receive(:terminate).with(pid) do
      File.delete(@run_dir.join("qemu.pid"))
      true
    end
    expect { @driver.stop(graceful_timeout: 0) }.to raise_error(not_exited)
  end

  def write_marker(started = nil)
    File.write(marker, YAML.dump("pid" => pid, "started" => started))
  end

  it "keeps the VM running after a failed wait" do
    halt_leaves_process

    expect(marker).to exist
    expect(@driver.running?).to be(true)
  end

  it "runs the halt steps again at the next halt and keeps the files" do
    halt_leaves_process
    allow(@driver).to receive(:terminate).with(pid).and_return(false)
    allow(@driver).to receive(:force_kill).with(pid).and_return(false)

    expect { @driver.stop(graceful_timeout: 0) }.to raise_error(not_exited)
    expect(@driver).to have_received(:force_kill).with(pid)
    expect(marker).to exist
  end

  it "keeps the VM running when QEMU removes its pidfile during the SIGKILL wait" do
    File.write(@run_dir.join("qemu.pid"), pid.to_s)
    allow(@driver).to receive(:terminate).with(pid).and_return(false)
    allow(@driver).to receive(:force_kill).with(pid) do
      File.delete(@run_dir.join("qemu.pid"))
      false
    end

    expect { @driver.stop(graceful_timeout: 0) }.to raise_error(not_exited)
    expect(@driver).not_to have_received(:sleep).with(0.1)
    expect(@driver.running?).to be(true)
  end

  it "skips a marker that another state query removes during the read" do
    write_marker
    allow(File).to receive(:read).and_call_original
    allow(File).to receive(:read).with(marker).and_raise(Errno::ENOENT)

    expect(@driver.running?).to be(false)
  end

  it "removes the marker when the next halt ends the process" do
    write_marker
    allow(@driver).to receive(:terminate).with(pid) do
      allow(@driver).to receive(:process_exists?).with(pid).and_return(false)
      true
    end

    @driver.stop(graceful_timeout: 0)

    expect(marker).not_to exist
    expect(@driver.running?).to be(false)
  end

  it "drops the marker once the process ended" do
    write_marker
    allow(@driver).to receive(:process_exists?).with(pid).and_return(false)

    expect(@driver.running?).to be(false)
    expect(marker).not_to exist
  end

  it "ignores and removes a marker whose PID now names another process" do
    write_marker
    allow(@driver).to receive(:owned_by_vm?).with(pid, "/#{vm_id}/run/qemu.pid").and_return(false)

    expect(@driver.running?).to be(false)
    expect(marker).not_to exist
  end

  context "on Windows" do
    let(:identity) { VagrantPlugins::QEMU::Util::ProcessIdentity }
    let(:started) { 133_000_000_000_000_000 }

    before do
      allow(Gem).to receive(:win_platform?).and_return(true)
      allow(identity).to receive(:creation_time).with(pid).and_return(started)
    end

    it "records the creation time and keeps the VM running for that process" do
      halt_leaves_process

      expect(YAML.safe_load(marker.read)).to eq("pid" => pid, "started" => started)
      expect(@driver.running?).to be(true)
    end

    it "ignores and removes a marker of another process with the same PID" do
      write_marker(started - 1)

      expect(@driver.running?).to be(false)
      expect(marker).not_to exist
    end

    it "records the creation time from before the halt steps" do
      allow(identity).to receive(:creation_time).with(pid).and_return(started, started + 1)

      halt_leaves_process

      expect(YAML.safe_load(marker.read)["started"]).to eq(started)
      expect(@driver.running?).to be(false)
    end

    it "keeps the marker while the creation time cannot be read" do
      write_marker(started)
      allow(identity).to receive(:creation_time).with(pid).and_return(nil)

      expect(@driver.running?).to be(true)
      expect(marker).to exist
    end
  end
end
