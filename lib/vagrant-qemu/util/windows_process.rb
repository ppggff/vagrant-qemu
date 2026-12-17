module VagrantPlugins
  module QEMU
    module Util
      # Tells if a Windows process still runs.
      #
      # Process.kill(0, pid) only checks that Windows can open the process.
      # Windows can still open a process that ended while another program
      # holds a handle to it, so kill(0) reports that process as running.
      module WindowsProcess
        SYNCHRONIZE = 0x00100000
        WAIT_OBJECT_0 = 0
        WAIT_TIMEOUT = 258
        ERROR_ACCESS_DENIED = 5
        ERROR_INVALID_PARAMETER = 87
        OPEN_ATTEMPTS = 10

        # Loaded on first use, because Linux and macOS have no kernel32.dll.
        def self.kernel32
          @kernel32 ||= begin
            require "fiddle/import"
            Module.new do
              extend Fiddle::Importer
              dlload "kernel32.dll"
              extern "void* OpenProcess(unsigned long, int, unsigned long)"
              extern "unsigned long WaitForSingleObject(void*, unsigned long)"
              extern "int CloseHandle(void*)"
            end
          end
        end

        # A wait with a time limit of zero times out while the process runs.
        # If OpenProcess fails, the error code decides:
        # - 87: no process has this PID (ESRCH on other hosts).
        # - 5: another user owns the process, so it runs (EPERM on other hosts).
        # - 0: Windows can give this code while a process ends, so try again.
        def self.running?(pid)
          error = nil
          OPEN_ATTEMPTS.times do
            handle = kernel32.OpenProcess(SYNCHRONIZE, 0, pid)
            return wait_state(handle) unless handle.to_i.zero?
            error = last_error
            return false if error == ERROR_INVALID_PARAMETER
            return true if error == ERROR_ACCESS_DENIED
            sleep 0.1
          end
          raise Errors::ConfigError, err: "Cannot open QEMU process #{pid}: Windows error #{error}"
        end

        def self.wait_state(handle)
          result = kernel32.WaitForSingleObject(handle, 0)
          raise Errors::ConfigError, err: "Cannot determine QEMU process state" unless [WAIT_OBJECT_0, WAIT_TIMEOUT].include?(result)
          result == WAIT_TIMEOUT
        ensure
          kernel32.CloseHandle(handle)
        end

        def self.last_error
          Fiddle.win32_last_error
        end
        private_class_method :kernel32, :wait_state, :last_error
      end
    end
  end
end
