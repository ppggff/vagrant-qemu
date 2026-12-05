require "spec_helper"

describe VagrantPlugins::QEMU::Driver, "import of the aarch64 firmware pair" do
  around(:each) do |example|
    with_temp_dir do |dir|
      @data_dir = dir.join("data")
      @qemu_dir = dir.join("qemu")
      FileUtils.mkdir_p([@data_dir, @qemu_dir, dir.join("tmp")])
      File.write(@qemu_dir.join("edk2-aarch64-code.fd"), "code")
      File.write(@qemu_dir.join("edk2-arm-vars.fd"), "vars")
      FileUtils.chmod(0444, @qemu_dir.join("edk2-arm-vars.fd"))
      @tmp_base = dir.join("tmp")
      example.run
    end
  end

  subject { described_class.new(nil, @data_dir, @tmp_base) }

  before do
    @commands = []
    allow(subject).to receive(:execute) do |*cmd, **_opts|
      @commands << cmd
      ""
    end
  end

  let(:options) do
    { arch: "aarch64", firmware_format: "raw", qemu_dir: @qemu_dir, image_path: [], extra_image_opts: nil, disk_resize: nil }
  end

  it "copies the pair from qemu_dir without the cp and chmod commands" do
    id_dir = @data_dir.join(subject.import(options)[:id])

    expect(File.read(id_dir.join("edk2-aarch64-code.fd"))).to eq("code")
    expect(File.read(id_dir.join("edk2-arm-vars.fd"))).to eq("vars")
    expect(File.writable?(id_dir.join("edk2-arm-vars.fd"))).to be(true)
    expect(@commands.map(&:first)).not_to include("cp", "chmod")
  end
end
