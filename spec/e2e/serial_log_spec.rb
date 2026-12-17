require_relative "helper"

describe "serial_log_file", :requires_qemu do
  around(:each) do |example|
    with_temp_dir do |dir|
      @work_dir = dir.join("project")
      FileUtils.mkdir_p(@work_dir)
      File.write(@work_dir.join("Vagrantfile"), vagrantfile)
      example.run
      vagrant_destroy(@work_dir)
    end
  end

  def vagrantfile
    <<~RUBY
      Vagrant.configure("2") do |config|
        config.vm.box = "#{test_box}"
        config.vm.box_check_update = false
        config.vm.synced_folder ".", "/vagrant", disabled: true
        config.vm.provider "qemu" do |qe|
          qe.memory = "2G"
          qe.serial_log_file = "logs/serial,1.log"
        end
      end
    RUBY
  end

  # vagrant runs in the folder of rspec. The file is in the project folder only
  # when the provider resolves the relative path against that folder.
  it "keeps the serial output of each start in the file" do
    log = @work_dir.join("logs", "serial,1.log")

    result = vagrant_up(@work_dir)
    expect(result[:exit_code]).to eq(0), result.inspect
    first = File.binread(log)
    expect(first).not_to be_empty

    result = vagrant_halt(@work_dir)
    expect(result[:exit_code]).to eq(0), result.inspect
    halted = File.binread(log)
    expect(halted).to start_with(first)

    result = vagrant_up(@work_dir)
    expect(result[:exit_code]).to eq(0), result.inspect
    second = File.binread(log)
    expect(second).to start_with(halted)
    expect(second.bytesize).to be > halted.bytesize
  end
end
