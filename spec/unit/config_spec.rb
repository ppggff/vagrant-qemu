require "spec_helper"

describe VagrantPlugins::QEMU::Config do
  subject { described_class.new }

  # Build a config with the host detection stubbed, then finalize.
  def finalized(host_arch:, host_accel:, arch: nil)
    config = described_class.new
    allow(config).to receive(:host_arch).and_return(host_arch)
    allow(config).to receive(:host_accel).and_return(host_accel)
    config.arch = arch unless arch.nil?
    config.finalize!
    config
  end

  describe "defaults (host-aware)" do
    context "native arm64 macOS (Apple Silicon)" do
      subject { finalized(host_arch: "aarch64", host_accel: "hvf") }

      its(:arch) { is_expected.to eq "aarch64" }
      its(:machine) { is_expected.to eq "virt,highmem=on,accel=hvf" }
      its(:cpu) { is_expected.to eq "host" }
      its(:net_device) { is_expected.to eq "virtio-net-device" }
    end

    context "native x86_64 macOS (Intel)" do
      subject { finalized(host_arch: "x86_64", host_accel: "hvf") }

      its(:arch) { is_expected.to eq "x86_64" }
      its(:machine) { is_expected.to eq "q35,accel=hvf" }
      its(:cpu) { is_expected.to eq "host" }
      its(:net_device) { is_expected.to eq "virtio-net-pci" }
    end

    context "native x86_64 Linux" do
      subject { finalized(host_arch: "x86_64", host_accel: "kvm") }

      its(:machine) { is_expected.to eq "q35,accel=kvm" }
      its(:cpu) { is_expected.to eq "host" }
    end

    context "emulation: x86_64 guest on an arm64 host" do
      subject { finalized(host_arch: "aarch64", host_accel: "hvf", arch: "x86_64") }

      its(:machine) { is_expected.to eq "q35,accel=tcg" }
      its(:cpu) { is_expected.to eq "max" }
      its(:net_device) { is_expected.to eq "virtio-net-pci" }
    end

    it "ssh_port stays 50022 regardless of host" do
      expect(finalized(host_arch: "x86_64", host_accel: "kvm").ssh_port).to eq 50022
    end

    it "disables the parallel port instead of attaching a null-backed device" do
      # "-parallel null" still instantiates the isa-parallel device (guest sees
      # it, output discarded); some distro qemu-kvm builds (e.g. Rocky/RHEL)
      # don't compile that device in, so instantiating it crashes. "none" skips
      # device creation entirely and works everywhere.
      expect(finalized(host_arch: "x86_64", host_accel: "kvm").other_default)
        .to eq %w(-parallel none -monitor none -display none -vga none)
    end
  end

  describe "#default_qemu_dir" do
    it "honors QEMU_DIR above everything" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("QEMU_DIR").and_return("/custom/qemu")
      expect(subject.send(:default_qemu_dir, "x86_64")).to eq "/custom/qemu"
    end

    it "derives from HOMEBREW_PREFIX when QEMU_DIR is unset" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("QEMU_DIR").and_return(nil)
      allow(ENV).to receive(:[]).with("HOMEBREW_PREFIX").and_return("/opt/hb")
      expect(subject.send(:default_qemu_dir, "x86_64")).to eq "/opt/hb/share/qemu"
    end

    context "platform default (no env overrides)" do
      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("QEMU_DIR").and_return(nil)
        allow(ENV).to receive(:[]).with("HOMEBREW_PREFIX").and_return(nil)
      end

      it "uses the host's Homebrew path for every guest architecture on macOS" do
        skip "darwin-only assertion" unless RbConfig::CONFIG["host_os"] =~ /darwin/
        prefix = subject.send(:host_arch) == "aarch64" ? "/opt/homebrew" : "/usr/local"
        expect(subject.send(:default_qemu_dir, "aarch64")).to eq "#{prefix}/share/qemu"
        expect(subject.send(:default_qemu_dir, "x86_64")).to eq "#{prefix}/share/qemu"
      end
    end
  end

  describe "ssh_port string to integer" do
    it "converts string to integer" do
      config = described_class.new
      config.ssh_port = "50022"
      config.finalize!
      expect(config.ssh_port).to eq 50022
    end
  end

  describe "merge" do
    it "preserves custom values" do
      subject.finalize!
      other = described_class.new
      other.memory = "8G"
      other.finalize!

      result = subject.merge(other)
      expect(result.memory).to eq "8G"
    end
  end

  describe "explicit values are never overridden by defaults" do
    it "keeps machine as nil after finalize (omits the -machine arg)" do
      config = described_class.new
      config.machine = nil
      config.finalize!
      expect(config.machine).to be_nil
    end

    it "keeps a user-specified cpu" do
      config = described_class.new
      config.cpu = "qemu64"
      config.finalize!
      expect(config.cpu).to eq "qemu64"
    end

    it "keeps a user-specified qemu_dir" do
      config = described_class.new
      config.qemu_dir = "/somewhere/else"
      config.finalize!
      expect(config.qemu_dir).to eq "/somewhere/else"
    end
  end

  describe "serial_log_file" do
    it "defaults to nil" do
      config = described_class.new
      config.finalize!
      expect(config.serial_log_file).to be_nil
    end
  end

  describe "advanced network options" do
    it "preserves advanced_network=true" do
      config = described_class.new
      config.advanced_network = true
      config.finalize!
      expect(config.advanced_network).to eq true
    end

    it "preserves custom net_mode" do
      config = described_class.new
      config.net_mode = :vmnet_shared
      config.finalize!
      expect(config.net_mode).to eq :vmnet_shared
    end
  end

  describe "socket_vmnet paths" do
    it "defaults to Apple Silicon Homebrew prefix when HOMEBREW_PREFIX is unset" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("HOMEBREW_PREFIX").and_return(nil)
      config = finalized(host_arch: "aarch64", host_accel: "hvf")
      expect(config.socket_vmnet_socket).to eq "/opt/homebrew/var/run/socket_vmnet"
      expect(config.socket_vmnet_client).to eq "/opt/homebrew/opt/socket_vmnet/bin/socket_vmnet_client"
    end

    it "defaults to Intel Homebrew prefix when HOMEBREW_PREFIX is unset" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("HOMEBREW_PREFIX").and_return(nil)
      config = finalized(host_arch: "x86_64", host_accel: "hvf")
      expect(config.socket_vmnet_socket).to eq "/usr/local/var/run/socket_vmnet"
    end

    it "derives from HOMEBREW_PREFIX when set" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("HOMEBREW_PREFIX").and_return("/opt/hb")
      config = finalized(host_arch: "aarch64", host_accel: "hvf")
      expect(config.socket_vmnet_socket).to eq "/opt/hb/var/run/socket_vmnet"
      expect(config.socket_vmnet_client).to eq "/opt/hb/opt/socket_vmnet/bin/socket_vmnet_client"
    end

    it "preserves user-specified paths" do
      config = described_class.new
      config.socket_vmnet_socket = "/tmp/sv.sock"
      config.socket_vmnet_client = "/tmp/sv_client"
      config.finalize!
      expect(config.socket_vmnet_socket).to eq "/tmp/sv.sock"
      expect(config.socket_vmnet_client).to eq "/tmp/sv_client"
    end
  end

  describe "firmware templates" do
    def errors_for(firmware, efi_vars)
      config = described_class.new
      config.firmware = firmware
      config.efi_vars = efi_vars
      config.finalize!
      config.validate(nil)["QEMU Provider"]
    end

    it "defaults both options to nil" do
      config = described_class.new
      config.finalize!
      expect(config.firmware).to be_nil
      expect(config.efi_vars).to be_nil
    end

    it "requires the two options together" do
      expect(errors_for("/fw/code.fd", nil)).to eq ["firmware and efi_vars must be set together"]
      expect(errors_for(nil, "/fw/vars.fd")).to eq ["firmware and efi_vars must be set together"]
    end

    it "does not check the files, so halt and destroy work after a template is gone" do
      expect(errors_for("/definitely/not/here/code.fd", "/definitely/not/here/vars.fd")).to be_empty
    end
  end
end
