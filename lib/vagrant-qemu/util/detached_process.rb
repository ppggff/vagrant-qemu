module VagrantPlugins
  module QEMU
    module Util
      # Starts a Windows process without a console.
      #
      # Process.spawn gives the child the console of its parent. When that
      # console closes, Windows ends every process that uses it, and the guest
      # gets no shutdown. A child with DETACHED_PROCESS has no console.
      #
      # The child gets only its three standard handles, and no pipe of
      # Vagrant. Otherwise a program that reads the output of Vagrant waits
      # until QEMU ends.
      module DetachedProcess
        DETACHED_PROCESS = 0x00000008
        CREATE_NEW_PROCESS_GROUP = 0x00000200
        CREATE_UNICODE_ENVIRONMENT = 0x00000400
        EXTENDED_STARTUPINFO_PRESENT = 0x00080000
        STARTF_USESTDHANDLES = 0x00000100
        PROC_THREAD_ATTRIBUTE_HANDLE_LIST = 0x00020002
        GENERIC_READ = 0x80000000
        GENERIC_WRITE = 0x40000000
        FILE_SHARE_READ_WRITE = 0x00000003
        OPEN_EXISTING = 3
        CREATE_ALWAYS = 2
        FILE_ATTRIBUTE_NORMAL = 0x80
        POINTER_SIZE = [0].pack("J").bytesize
        INVALID_HANDLE = (1 << (8 * POINTER_SIZE)) - 1

        # Loaded on first use, because Linux and macOS have no kernel32.dll.
        def self.kernel32
          @kernel32 ||= begin
            require "fiddle/import"
            Module.new do
              extend Fiddle::Importer
              dlload "kernel32.dll"
              extern "void* CreateFileW(void*, unsigned long, unsigned long, void*, unsigned long, unsigned long, void*)"
              extern "int CloseHandle(void*)"
              extern "int InitializeProcThreadAttributeList(void*, unsigned long, unsigned long, void*)"
              extern "int UpdateProcThreadAttribute(void*, unsigned long, size_t, void*, size_t, void*, void*)"
              extern "void DeleteProcThreadAttributeList(void*)"
              extern "int CreateProcessW(void*, void*, void*, void*, int, unsigned long, void*, void*, void*, void*)"
            end
          end
        end

        def self.spawn(argv, stdout:, stderr:)
          handles = []
          attributes = nil
          begin
            handles << open_handle("NUL", GENERIC_READ, OPEN_EXISTING)
            handles << open_handle(stdout, GENERIC_WRITE, CREATE_ALWAYS)
            handles << (stderr == stdout ? handles[1] : open_handle(stderr, GENERIC_WRITE, CREATE_ALWAYS))
            inherited = handles.uniq
            attributes = handle_list(inherited)
            startup = startup_info(attributes.fetch(:list), handles)
            information = Fiddle::Pointer.malloc(2 * POINTER_SIZE + 8, Fiddle::RUBY_FREE)
            command = wide(command_line(argv))
            flags = DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT
            if kernel32.CreateProcessW(nil, command, nil, nil, 1, flags, nil, nil, startup, information).zero?
              raise windows_error("CreateProcessW #{argv.first}")
            end
            kernel32.CloseHandle(information[0, POINTER_SIZE].unpack1("J"))
            kernel32.CloseHandle(information[POINTER_SIZE, POINTER_SIZE].unpack1("J"))
            information[2 * POINTER_SIZE, 4].unpack1("L")
          ensure
            kernel32.DeleteProcThreadAttributeList(attributes.fetch(:list)) if attributes
            handles.uniq.each { |handle| kernel32.CloseHandle(handle) }
          end
        end

        # Quotes each argument as CommandLineToArgvW and the Microsoft C runtime
        # split it, so the new program gets the same arguments.
        def self.command_line(argv)
          argv.map { |argument| quote(argument.to_s) }.join(" ")
        end

        def self.quote(argument)
          return argument unless argument.empty? || argument.match?(/[\s"]/)
          quoted = +"\""
          backslashes = 0
          argument.each_char do |character|
            if character == "\\"
              backslashes += 1
            elsif character == "\""
              quoted << "\\" * (2 * backslashes + 1) << character
              backslashes = 0
            else
              quoted << "\\" * backslashes << character
              backslashes = 0
            end
          end
          quoted << "\\" * (2 * backslashes) << "\""
        end

        def self.wide(text)
          (text + "\0").encode("UTF-16LE")
        end

        def self.open_handle(path, access, disposition)
          # SECURITY_ATTRIBUTES with bInheritHandle set. The handle list of
          # CreateProcessW accepts only handles that a child can inherit.
          security = POINTER_SIZE == 8 ? [24, 0, 1].pack("L x4 Q L x4") : [12, 0, 1].pack("L3")
          handle = kernel32.CreateFileW(wide(path.to_s), access, FILE_SHARE_READ_WRITE, security, disposition, FILE_ATTRIBUTE_NORMAL, nil).to_i
          raise windows_error("CreateFileW #{path}") if handle.zero? || handle == INVALID_HANDLE
          handle
        end

        def self.handle_list(handles)
          size = [0].pack("J")
          kernel32.InitializeProcThreadAttributeList(nil, 1, 0, size)
          list = Fiddle::Pointer.malloc(size.unpack1("J"), Fiddle::RUBY_FREE)
          raise windows_error("InitializeProcThreadAttributeList") if kernel32.InitializeProcThreadAttributeList(list, 1, 0, size).zero?
          values = Fiddle::Pointer[handles.pack("J*")]
          if kernel32.UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, values, handles.size * POINTER_SIZE, nil, nil).zero?
            kernel32.DeleteProcThreadAttributeList(list)
            raise windows_error("UpdateProcThreadAttribute")
          end
          {list: list, values: values}
        end

        # STARTUPINFOEXW: a STARTUPINFOW structure with the three standard
        # handles, and then a pointer to the attribute list.
        def self.startup_info(list, handles)
          pointer = POINTER_SIZE
          base = pointer == 8 ? 104 : 68
          info = [base + pointer].pack("L")
          info << ("\0" * (pointer == 8 ? 4 : 0)) << ([0].pack("J") * 3)
          info << [0, 0, 0, 0, 0, 0, 0, STARTF_USESTDHANDLES].pack("L8")
          info << [0, 0].pack("S2") << ("\0" * (pointer == 8 ? 4 : 0)) << [0].pack("J")
          info << handles.pack("J3") << [list.to_i].pack("J")
          raise "STARTUPINFOEXW layout" unless info.bytesize == base + pointer
          Fiddle::Pointer[info]
        end

        # Not SystemCallError: it reads a Windows code as a C error number, so
        # Windows code 3 (path not found) becomes ESRCH (no such process).
        def self.windows_error(call)
          Errors::ConfigError.new(err: "#{call} failed: Windows error #{last_error}")
        end

        def self.last_error
          Fiddle.win32_last_error
        end
        private_class_method :kernel32, :quote, :wide, :open_handle, :handle_list, :startup_info, :windows_error, :last_error
      end
    end
  end
end
