require "spec_helper"

describe "serial endpoint discovery" do
  around do |example|
    with_temp_dir do |dir|
      @driver = VagrantPlugins::QEMU::Driver.new("vm", dir.join("data"), dir.join("tmp"))
      @runtime_dir = @driver.tmp_dir.join("vm")
      FileUtils.mkdir_p(@runtime_dir)
      example.run
    end
  end

  it "returns the machine's actual runtime socket directory" do
    expect(@driver.serial_endpoint(nil)).to eq(type: :unix, path: @runtime_dir.join("qemu_socket_serial").to_s)
  end

  it "uses configured TCP serial for older runtime files" do
    File.write(@runtime_dir.join("options.yml"), { control_port: 33333 }.to_yaml)
    expect(@driver.serial_endpoint(33334)).to eq(type: :tcp, host: "127.0.0.1", port: 33334)
  end

  it "uses the running instance's TCP port after configuration changes" do
    File.write(@runtime_dir.join("options.yml"), { debug_port: 33334 }.to_yaml)
    expect(@driver.serial_endpoint(44444)).to eq(type: :tcp, host: "127.0.0.1", port: 33334)
  end

  it "keeps the running instance's Unix endpoint after a TCP configuration change" do
    File.write(@runtime_dir.join("options.yml"), { debug_port: nil }.to_yaml)
    expect(@driver.serial_endpoint(44444)).to eq(type: :unix, path: @runtime_dir.join("qemu_socket_serial").to_s)
  end

  it "uses the socket path recorded at launch, even under another VAGRANT_HOME" do
    run_dir = @driver.data_dir.join("vm", "run")
    FileUtils.mkdir_p(run_dir)
    File.write(run_dir.join("options.yml"), { debug_port: nil, serial_socket: "/elsewhere/qemu_socket_serial" }.to_yaml)
    other_home = VagrantPlugins::QEMU::Driver.new("vm", @driver.data_dir, @driver.tmp_dir.dirname.join("other-home-tmp"))
    expect(other_home.serial_endpoint(nil)).to eq(type: :unix, path: "/elsewhere/qemu_socket_serial")
  end

  # 0.8.0 accepted a socket path of 104 to 107 bytes on Linux. A VM that
  # runs during the upgrade still has its long path in options.yml.
  it "keeps a long serial path that an earlier version recorded" do
    recorded = File.join("/run", "s" * 81, "qemu_socket_serial")
    run_dir = @driver.data_dir.join("vm", "run")
    FileUtils.mkdir_p(run_dir)
    File.write(run_dir.join("options.yml"), { debug_port: nil, serial_socket: recorded }.to_yaml)
    long_tmp = VagrantPlugins::QEMU::Driver.new("vm", @driver.data_dir, @driver.tmp_dir.dirname.join("t" * 150))

    expect(recorded.bytesize).to eq 105
    expect(long_tmp.serial_endpoint(nil)).to eq(type: :unix, path: recorded)
    expect(File.exist?(long_tmp.send(:short_socket_dir).to_s)).to be false
  end

  it "does not invent an endpoint for an uncreated machine" do
    driver = VagrantPlugins::QEMU::Driver.new(nil, @driver.data_dir, @driver.tmp_dir)
    expect(driver.serial_endpoint(33334)).to be_nil
  end
end
