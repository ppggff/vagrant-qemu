require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "firmware and efi_vars templates" do
  let(:vm_id) { "vq_testid123" }

  around(:each) do |example|
    with_temp_dir do |dir|
      @data_dir = dir.join("data")
      @tmp_base = dir.join("tmp")
      @id_dir = @data_dir.join(vm_id)
      FileUtils.mkdir_p([@id_dir, @tmp_base])
      FileUtils.touch(@id_dir.join("linked-box.img"))
      @code = dir.join("code.fd")
      @vars = dir.join("vars.fd")
      File.write(@code, "code template")
      File.write(@vars, "vars template")
      FileUtils.chmod(0444, @vars)
      example.run
    end
  end

  subject { described_class.new(vm_id, @data_dir, @tmp_base) }

  let(:base_options) do
    {
      ssh_host: "127.0.0.1", ssh_port: 50022,
      arch: "x86_64", machine: "q35,accel=kvm",
      cpu: "host", smp: "2", memory: "4G",
      net_device: "virtio-net-pci", drive_interface: "virtio",
      qemu_bin: nil, extra_qemu_args: [], extra_netdev_args: nil,
      extra_drive_args: nil, ports: [], control_port: nil,
      debug_port: nil, no_daemonize: false, firmware_format: "raw",
      other_default: %w(-parallel none -monitor none -display none -vga none),
      extra_image_opts: nil, advanced_network: false,
      net_mode: :auto, private_networks: [],
      vmnet_interface: "en0", tap_device: nil, mcast_addr: nil,
    }
  end
  let(:templates) { { firmware: @code.to_s, efi_vars: @vars.to_s } }

  before do
    VagrantPlugins::QEMU::Plugin.setup_i18n
    @captured_cmd = nil
    allow(subject).to receive(:execute) do |*cmd, **_opts|
      @captured_cmd = cmd
      ""
    end
    allow(subject).to receive(:running?).and_return(false)
    allow(Vagrant::Util::Which).to receive(:which).and_return("/usr/bin/qemu-system-x86_64")
  end

  def pflash_args
    @captured_cmd.select { |arg| arg.start_with?("if=pflash") }
  end

  it "attaches per-VM copies as pflash units 0 and 1 on x86_64" do
    subject.start(base_options.merge(templates))
    expect(pflash_args).to eq [
      "if=pflash,format=raw,unit=0,file=#{@id_dir.join("firmware.fd")},readonly=on",
      "if=pflash,format=raw,unit=1,file=#{@id_dir.join("efi-vars.fd")}",
    ]
    expect(File.read(@id_dir.join("firmware.fd"))).to eq "code template"
    expect(File.read(@id_dir.join("efi-vars.fd"))).to eq "vars template"
    expect(File.writable?(@id_dir.join("efi-vars.fd"))).to be(true)
  end

  it "adds no pflash drive on x86_64 without the options" do
    subject.start(base_options)
    expect(pflash_args).to be_empty
  end

  it "uses the templates instead of the qemu_dir pair on aarch64" do
    subject.start(base_options.merge(templates, arch: "aarch64"))
    expect(pflash_args.join(" ")).to include(@id_dir.join("firmware.fd").to_s)
    expect(pflash_args.join(" ")).not_to include("edk2-aarch64-code.fd")
  end

  it "uses the raw format when firmware_format is nil" do
    subject.start(base_options.merge(templates, firmware_format: nil))
    expect(pflash_args).to all(include("format=raw"))
    expect(pflash_args.size).to eq 2
  end

  it "keeps an existing variable store on the next start" do
    subject.start(base_options.merge(templates))
    File.write(@id_dir.join("efi-vars.fd"), "boot entries of the guest")
    subject.start(base_options.merge(templates))
    expect(File.read(@id_dir.join("efi-vars.fd"))).to eq "boot entries of the guest"
  end

  it "makes the copies at start for a VM imported without the options" do
    importer = described_class.new(nil, @data_dir, @tmp_base)
    allow(importer).to receive(:execute).and_return("")
    id = importer.import(arch: "x86_64", firmware_format: "raw", image_path: [], extra_image_opts: nil, disk_resize: nil)[:id]
    driver = described_class.new(id, @data_dir, @tmp_base)
    allow(driver).to receive(:execute).and_return("")
    allow(driver).to receive(:running?).and_return(false)
    expect(@data_dir.join(id, "firmware.fd")).not_to exist

    driver.start(base_options.merge(templates))

    expect(File.read(@data_dir.join(id, "firmware.fd"))).to eq "code template"
    expect(File.read(@data_dir.join(id, "efi-vars.fd"))).to eq "vars template"
  end

  it "fails with the path of an absent template when no copy exists" do
    missing = @code.dirname.join("missing.fd").to_s
    expect { subject.start(base_options.merge(templates, efi_vars: missing)) }
      .to raise_error(VagrantPlugins::QEMU::Errors::ConfigError, /Firmware template not found: #{Regexp.escape(missing)}/)
  end

  it "starts from the copies after the templates are gone" do
    subject.start(base_options.merge(templates))
    FileUtils.rm_f([@code, @vars])
    expect { subject.start(base_options.merge(templates)) }.not_to raise_error
    expect(pflash_args.size).to eq 2
  end

  it "makes the copies at import without reading qemu_dir" do
    importer = described_class.new(nil, @data_dir, @tmp_base)
    allow(importer).to receive(:execute).and_return("")
    id = importer.import(templates.merge(arch: "aarch64", firmware_format: "raw", qemu_dir: Pathname.new("/definitely/not/here"),
                                         image_path: [], extra_image_opts: nil, disk_resize: nil))[:id]
    expect(File.read(@data_dir.join(id, "firmware.fd"))).to eq "code template"
    expect(File.read(@data_dir.join(id, "efi-vars.fd"))).to eq "vars template"
    expect(@data_dir.join(id, "edk2-aarch64-code.fd")).not_to exist
  end
end
