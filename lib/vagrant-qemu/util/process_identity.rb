require "fiddle/import"

module VagrantPlugins
  module QEMU
    module Util
      # Reads the creation time (the time when the process started) of a
      # Windows process. Windows can give the PID of an ended process to a
      # new process. The new process has a different creation time, so the
      # PID and the creation time together identify one process.
      module ProcessIdentity
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        FILETIME_SIZE = 8

        # Loads kernel32.dll the first time that it is necessary. Linux and
        # macOS do not have this file.
        def self.kernel32
          @kernel32 ||= Module.new do
            extend Fiddle::Importer
            dlload "kernel32.dll"
            extern "void* OpenProcess(unsigned long, int, unsigned long)"
            extern "int GetProcessTimes(void*, void*, void*, void*, void*)"
            extern "int CloseHandle(void*)"
          end
        end

        # Returns the creation time as a Windows FILETIME (the number of 100 ns
        # steps since the year 1601). Returns nil if Windows cannot open the
        # process or cannot read its times.
        def self.creation_time(pid)
          handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid)
          return nil if handle.to_i.zero?
          begin
            times = Fiddle::Pointer.malloc(FILETIME_SIZE * 4, Fiddle::RUBY_FREE)
            ok = kernel32.GetProcessTimes(handle, times, times + FILETIME_SIZE,
                                          times + FILETIME_SIZE * 2, times + FILETIME_SIZE * 3)
            ok.zero? ? nil : times[0, FILETIME_SIZE].unpack1("Q<")
          ensure
            kernel32.CloseHandle(handle)
          end
        end
        private_class_method :kernel32
      end
    end
  end
end
