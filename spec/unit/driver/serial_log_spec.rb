require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "serial_log_file" do
  let(:vm_id) { "vq_serial" }

  around(:each) do |example|
    with_temp_dir do |dir|
      @dir = dir
      @data_dir = dir.join("data")
      FileUtils.mkdir_p(@data_dir.join(vm_id))
      FileUtils.touch(@data_dir.join(vm_id, "linked-box.img"))
      @driver = described_class.new(vm_id, @data_dir, dir.join("tmp"))
      example.run
    end
  end

  before do
    allow(Vagrant::Util::Which).to receive(:which).and_return("/usr/bin/qemu-system-x86_64")
    allow(@driver).to receive(:running?).and_return(false)
    allow(@driver).to receive(:execute) { |*argv, **_| @launched = argv }
  end

  # TCP ports, so that no socket path depends on the length of the temp
  # folder of the host.
  def options(**overrides)
    { ssh_port: 50022, arch: "x86_64", net_device: nil, drive_interface: "virtio", ports: [],
      control_port: 33333, debug_port: 33334, no_daemonize: false, firmware_format: nil,
      other_default: [], extra_qemu_args: [] }.merge(overrides)
  end

  it "appends the serial output to the file on the one serial chardev" do
    log = @dir.join("logs", "com1.log").to_s
    @driver.start(options(serial_log_file: log))

    expect(@launched.count("-serial")).to eq 1
    expect(@launched.grep(/id=ser0/).first).to end_with(",logfile=#{log},logappend=on")
    expect(File.directory?(File.dirname(log))).to be true
  end

  it "doubles each comma of the path, as QEMU reads ,, as one comma" do
    log = @dir.join("a,b", "com1.log").to_s
    @driver.start(options(serial_log_file: log))

    expect(@launched.grep(/id=ser0/).first).to end_with(",logfile=#{log.gsub(",", ",,")},logappend=on")
    expect(File.directory?(@dir.join("a,b"))).to be true
  end

  it "adds no log file without the option" do
    @driver.start(options)
    expect(@launched.grep(/logfile=/)).to be_empty
  end
end
