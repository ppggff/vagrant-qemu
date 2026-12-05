require_relative "helper"

OVMF_CODE = "/usr/share/OVMF/OVMF_CODE_4M.fd"
OVMF_VARS = "/usr/share/OVMF/OVMF_VARS_4M.fd"

describe "boot with the firmware and efi_vars options", :requires_qemu do
  before do
    unless RbConfig::CONFIG["host_cpu"] =~ /x86_64|amd64/ && File.file?(OVMF_CODE) && File.file?(OVMF_VARS)
      skip "needs OVMF_CODE_4M.fd and OVMF_VARS_4M.fd in /usr/share/OVMF on an x86_64 host"
    end
  end

  around(:each) do |example|
    with_temp_dir do |dir|
      @work_dir = dir.join("project")
      FileUtils.mkdir_p(@work_dir)
      # The VM gets copies of these, so the example can delete them.
      @code = dir.join("code.fd")
      @vars = dir.join("vars.fd")
      FileUtils.cp(OVMF_CODE, @code) if File.file?(OVMF_CODE)
      FileUtils.cp(OVMF_VARS, @vars) if File.file?(OVMF_VARS)
      example.run
    end
  end

  # A skipped example wrote no Vagrantfile and started no VM.
  after do
    vagrant_destroy(@work_dir) if @work_dir.join("Vagrantfile").file?
  end

  def write_vagrantfile(uefi:)
    templates = uefi ? "qe.firmware = \"#{@code}\"\n    qe.efi_vars = \"#{@vars}\"" : ""
    File.write(@work_dir.join("Vagrantfile"), <<~RUBY)
      Vagrant.configure("2") do |config|
        config.vm.box = "#{test_box}"
        config.vm.box_check_update = false
        config.vm.synced_folder ".", "/vagrant", disabled: true
        config.vm.provider "qemu" do |qe|
          qe.memory = "2G"
          #{templates}
        end
      end
    RUBY
  end

  def efi_exit_code
    vagrant_ssh(@work_dir, command: "test -d /sys/firmware/efi")[:exit_code]
  end

  def vm_dir
    machine = @work_dir.join(".vagrant", "machines", "default", "qemu")
    machine.join(File.read(machine.join("id")).strip)
  end

  it "boots with UEFI and starts again from its own copies after the templates are gone" do
    write_vagrantfile(uefi: true)
    result = vagrant_up(@work_dir, timeout: 600)
    expect(result[:exit_code]).to eq(0), result.inspect
    expect(efi_exit_code).to eq 0
    expect(vm_dir.join("firmware.fd")).to be_file
    expect(vm_dir.join("efi-vars.fd")).to be_file

    FileUtils.rm_f([@code, @vars])
    result = vagrant_halt(@work_dir)
    expect(result[:exit_code]).to eq(0), result.inspect
    result = vagrant_up(@work_dir, timeout: 600)
    expect(result[:exit_code]).to eq(0), result.inspect
    expect(efi_exit_code).to eq 0
  end

  it "adds the options to a VM that started without them" do
    write_vagrantfile(uefi: false)
    result = vagrant_up(@work_dir, timeout: 600)
    expect(result[:exit_code]).to eq(0), result.inspect
    expect(efi_exit_code).not_to eq 0

    result = vagrant_halt(@work_dir)
    expect(result[:exit_code]).to eq(0), result.inspect
    write_vagrantfile(uefi: true)
    result = vagrant_up(@work_dir, timeout: 600)
    expect(result[:exit_code]).to eq(0), result.inspect
    expect(efi_exit_code).to eq 0
  end
end
