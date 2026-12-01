require "fiddle"
require "fiddle/import"

module VagrantPlugins
  module QEMU
    module Util
      # Starts a Windows process that outlives the console of its caller.
      #
      # Process.spawn keeps the child on the caller's console. When an agent
      # tool, a terminal tab or a CI step closes that console, Windows ends
      # every process attached to it, and the Machine stops without a guest
      # shutdown. A DETACHED_PROCESS child has no console. Only the three
      # standard handles are inherited, so the child never holds a pipe of
      # Vagrant or of the process that started Vagrant.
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
        INVALID_HANDLE = (1 << (8 * Fiddle::SIZEOF_VOIDP)) - 1

        # Bound on first use: Linux and macOS load this file but have no kernel32.dll.
        def self.kernel32
          @kernel32 ||= Module.new do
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

        # Returns the PID. stdout and stderr are truncated log files.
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
            information = Fiddle::Pointer.malloc(2 * Fiddle::SIZEOF_VOIDP + 8, Fiddle::RUBY_FREE)
            command = wide(command_line(argv))
            flags = DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT
            if kernel32.CreateProcessW(nil, command, nil, nil, 1, flags, nil, nil, startup, information).zero?
              raise SystemCallError.new("CreateProcessW #{argv.first}", Fiddle.win32_last_error)
            end
            kernel32.CloseHandle(information[0, Fiddle::SIZEOF_VOIDP].unpack1("J"))
            kernel32.CloseHandle(information[Fiddle::SIZEOF_VOIDP, Fiddle::SIZEOF_VOIDP].unpack1("J"))
            information[2 * Fiddle::SIZEOF_VOIDP, 4].unpack1("L")
          ensure
            kernel32.DeleteProcThreadAttributeList(attributes.fetch(:list)) if attributes
            handles.uniq.each { |handle| kernel32.CloseHandle(handle) }
          end
        end

        # Quotes each argument the way CommandLineToArgvW and the MSVC runtime parse it.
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
          # SECURITY_ATTRIBUTES with bInheritHandle TRUE, so the handle can enter the handle list.
          security = Fiddle::SIZEOF_VOIDP == 8 ? [24, 0, 1].pack("L x4 Q L x4") : [12, 0, 1].pack("L3")
          handle = kernel32.CreateFileW(wide(path.to_s), access, FILE_SHARE_READ_WRITE, security, disposition, FILE_ATTRIBUTE_NORMAL, nil).to_i
          raise SystemCallError.new("CreateFileW #{path}", Fiddle.win32_last_error) if handle.zero? || handle == INVALID_HANDLE
          handle
        end

        def self.handle_list(handles)
          size = [0].pack("J")
          kernel32.InitializeProcThreadAttributeList(nil, 1, 0, size)
          list = Fiddle::Pointer.malloc(size.unpack1("J"), Fiddle::RUBY_FREE)
          raise SystemCallError.new("InitializeProcThreadAttributeList", Fiddle.win32_last_error) if kernel32.InitializeProcThreadAttributeList(list, 1, 0, size).zero?
          values = Fiddle::Pointer[handles.pack("J*")]
          if kernel32.UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, values, handles.size * Fiddle::SIZEOF_VOIDP, nil, nil).zero?
            kernel32.DeleteProcThreadAttributeList(list)
            raise SystemCallError.new("UpdateProcThreadAttribute", Fiddle.win32_last_error)
          end
          {list: list, values: values}
        end

        # STARTUPINFOEXW: STARTUPINFOW followed by the attribute list pointer.
        def self.startup_info(list, handles)
          pointer = Fiddle::SIZEOF_VOIDP
          base = pointer == 8 ? 104 : 68
          info = [base + pointer].pack("L")
          info << ("\0" * (pointer == 8 ? 4 : 0)) << ([0].pack("J") * 3)
          info << [0, 0, 0, 0, 0, 0, 0, STARTF_USESTDHANDLES].pack("L8")
          info << [0, 0].pack("S2") << ("\0" * (pointer == 8 ? 4 : 0)) << [0].pack("J")
          info << handles.pack("J3") << [list.to_i].pack("J")
          raise "STARTUPINFOEXW layout" unless info.bytesize == base + pointer
          Fiddle::Pointer[info]
        end
        private_class_method :kernel32, :quote, :wide, :open_handle, :handle_list, :startup_info
      end
    end
  end
end
