require "spec_helper"

describe VagrantPlugins::QEMU::Util::ProcessIdentity do
  let(:kernel32) { double("kernel32") }
  let(:handle) { 16 }
  let(:started) { 133_000_000_000_000_000 }

  before do
    allow(described_class).to receive(:kernel32).and_return(kernel32)
    allow(kernel32).to receive(:OpenProcess).with(0x1000, 0, 4242).and_return(handle)
    allow(kernel32).to receive(:CloseHandle).with(handle).and_return(1)
  end

  it "reads the creation time and closes the handle" do
    allow(kernel32).to receive(:GetProcessTimes) do |_handle, creation, *_other_times|
      creation[0, 8] = [started].pack("Q<")
      1
    end

    expect(described_class.creation_time(4242)).to eq(started)
    expect(kernel32).to have_received(:CloseHandle).with(handle)
  end

  it "gives nil for a process that it cannot open" do
    allow(kernel32).to receive(:OpenProcess).with(0x1000, 0, 4242).and_return(0)

    expect(described_class.creation_time(4242)).to be_nil
    expect(kernel32).not_to have_received(:CloseHandle)
  end

  it "gives nil and closes the handle when the times cannot be read" do
    allow(kernel32).to receive(:GetProcessTimes).and_return(0)

    expect(described_class.creation_time(4242)).to be_nil
    expect(kernel32).to have_received(:CloseHandle).with(handle)
  end
end
