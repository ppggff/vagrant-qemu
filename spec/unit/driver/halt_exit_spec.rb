require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "halt and the end of the QEMU process" do
  let(:vm_id) { "vq_exit" }
  let(:pid) { 4242 }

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
    allow(@driver).to receive(:live_instance).and_return([@run_dir, pid])
    allow(@driver).to receive(:running?).and_return(false)
    allow(@driver).to receive(:send_monitor).and_return(false)
    allow(@driver).to receive(:terminate).with(pid).and_return(true)
    allow(@driver).to receive(:sleep)
  end

  it "returns after the process ends, not when the pidfile goes" do
    polls = 0
    allow(@driver).to receive(:process_exists?).with(pid) { (polls += 1) <= 2 }

    @driver.stop(graceful_timeout: 0)

    expect(@driver).to have_received(:sleep).with(0.1).twice
  end

  it "stops waiting after the kill timeout for a zombie that stays" do
    allow(@driver).to receive(:process_exists?).with(pid).and_return(true)
    allow(@driver).to receive(:zombie?).with(pid).and_return(true)

    @driver.stop(graceful_timeout: 0)

    expect(@driver).to have_received(:sleep).with(0.1).exactly(described_class::KILL_TIMEOUT * 10).times
  end

  it "reports a QEMU that still runs after the wait" do
    allow(@driver).to receive(:process_exists?).with(pid).and_return(true)
    allow(@driver).to receive(:zombie?).with(pid).and_return(false)

    expect { @driver.stop(graceful_timeout: 0) }.to raise_error(VagrantPlugins::QEMU::Errors::QemuDidNotExit)
  end

  it "keeps the error of a failed halt step and does not wait again" do
    not_owned = VagrantPlugins::QEMU::Errors::QemuProcessNotOwned.new(pid: pid)
    allow(@driver).to receive(:terminate).with(pid).and_return(false)
    allow(@driver).to receive(:force_kill).with(pid).and_raise(not_owned)
    allow(@driver).to receive(:process_exists?).with(pid).and_return(true)

    expect { @driver.stop(graceful_timeout: 0) }.to raise_error(VagrantPlugins::QEMU::Errors::QemuProcessNotOwned)
    expect(@driver).not_to have_received(:sleep).with(0.1)
  end
end
