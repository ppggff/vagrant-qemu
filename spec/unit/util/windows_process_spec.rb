require "spec_helper"
require "fiddle"
require "vagrant-qemu/util/windows_process"

describe VagrantPlugins::QEMU::Util::WindowsProcess do
  let(:kernel32) { double("kernel32") }
  let(:null) { Fiddle::Pointer.new(0) }

  before do
    allow(described_class).to receive(:kernel32).and_return(kernel32)
    allow(described_class).to receive(:sleep)
    allow(kernel32).to receive(:OpenProcess).and_return(null)
  end

  def running_with_errors(*codes)
    allow(described_class).to receive(:last_error).and_return(*codes)
    described_class.running?(4242)
  end

  it "reports a process of another user as running" do
    expect(running_with_errors(5)).to eq true
  end

  it "reports a PID without a process as not running" do
    expect(running_with_errors(87)).to eq false
  end

  it "opens again after error 0 and sees the end of the process" do
    expect(running_with_errors(0, 87)).to eq false
    expect(kernel32).to have_received(:OpenProcess).twice
  end

  it "opens again after error 0 and sees a live process" do
    handle = Fiddle::Pointer.new(16)
    allow(kernel32).to receive(:OpenProcess).and_return(null, handle)
    allow(described_class).to receive(:last_error).and_return(0)
    allow(kernel32).to receive(:WaitForSingleObject).with(handle, 0).and_return(258)
    expect(kernel32).to receive(:CloseHandle).with(handle)

    expect(described_class.running?(4242)).to eq true
  end

  it "raises when the open fails with an unclassified error each time" do
    allow(described_class).to receive(:last_error).and_return(0)

    expect { described_class.running?(4242) }.to raise_error(VagrantPlugins::QEMU::Errors::ConfigError, /Windows error 0/)
    expect(kernel32).to have_received(:OpenProcess).exactly(described_class::OPEN_ATTEMPTS).times
  end

  it "reads the state through the process handle" do
    handle = Fiddle::Pointer.new(16)
    allow(kernel32).to receive(:OpenProcess).and_return(handle)
    allow(kernel32).to receive(:WaitForSingleObject).with(handle, 0).and_return(0)
    expect(kernel32).to receive(:CloseHandle).with(handle)

    expect(described_class.running?(4242)).to eq false
  end
end

describe VagrantPlugins::QEMU::Util::WindowsProcess, ".running? on a Windows host" do
  before { skip "native Windows process state" unless Gem.win_platform? }

  it "reports a child that ended as not running while a handle to it stays open" do
    pid = Process.spawn(RbConfig.ruby, "-e", "exit 3")
    begin
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
      sleep 0.1 while described_class.running?(pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      expect(described_class.running?(pid)).to eq false
      # Ruby keeps a handle to its child until Process.wait, so kill(0) still
      # reports the child as running.
      expect(Process.kill(0, pid)).to eq 1
    ensure
      Process.wait(pid)
    end
  end
end
