# Ruby Process.spawn nao oferece CREATE_NO_WINDOW; usa a API nativa sem shell.
if ENV["OCRAN_EXECUTABLE"]
  begin
    dir = Gem::Specification.find_by_name("fiddle").extension_dir
    manifest = File.join(dir, "fiddle.so-assembly.manifest")
    unless File.exist?(manifest)
      File.write(manifest, '<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0"><assemblyIdentity type="win32" name="fiddle.so-assembly" version="1.0.0.0"/><file name="libffi-8.dll"/></assembly>')
    end
  rescue StandardError, Gem::MissingSpecError
    nil
  end
end
require "fiddle"

module HiddenProcess
  KERNEL = Fiddle.dlopen("kernel32.dll")
  CREATE = Fiddle::Function.new(KERNEL["CreateProcessW"],
    [Fiddle::TYPE_VOIDP] * 4 + [Fiddle::TYPE_INT] * 2 + [Fiddle::TYPE_VOIDP] * 4, Fiddle::TYPE_INT)
  CLOSE = Fiddle::Function.new(KERNEL["CloseHandle"], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
  WAIT = Fiddle::Function.new(KERNEL["WaitForSingleObject"], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG], Fiddle::TYPE_LONG)
  STATUS = Fiddle::Function.new(KERNEL["GetExitCodeProcess"], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
  TERMINATE = Fiddle::Function.new(KERNEL["TerminateProcess"], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT], Fiddle::TYPE_INT)

  def self.quote(value)
    '"' + value.to_s.gsub(/(\\*)"/) { "#{$1 * 2}\\\"" }.sub(/\\+\z/) { |slashes| slashes * 2 } + '"'
  end

  def self.start(*args, wait: false, env: {}, timeout: nil)
    command = (args.map { |arg| quote(arg) }.join(" ") + "\0").encode("UTF-16LE")
    startup = Fiddle::Pointer.malloc(104, Fiddle::RUBY_FREE)
    startup[0, 104] = "\0" * 104
    startup[0, 4] = [104].pack("L<")
    process = Fiddle::Pointer.malloc(24, Fiddle::RUBY_FREE)
    process[0, 24] = "\0" * 24
    environment = (ENV.to_h.merge(env).sort_by { |key, _| key.upcase }.map { |key, value| "#{key}=#{value}" }.join("\0") + "\0\0").encode("UTF-16LE")
    success = CREATE.call(0, Fiddle::Pointer[command], 0, 0, 0, 0x08000400, Fiddle::Pointer[environment], 0, startup, process)
    raise SystemCallError.new("CreateProcessW", Fiddle.win32_last_error) if success == 0
    handle, thread, pid = process[0, 20].unpack("Q<Q<L<")
    CLOSE.call(thread)
    return pid unless wait
    if WAIT.call(handle, timeout ? (timeout * 1000).to_i : -1) == 258
      TERMINATE.call(handle, 1)
      WAIT.call(handle, 5000)
      raise RuntimeError, "tempo esgotado (#{timeout}s)"
    end
    code = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    raise "GetExitCodeProcess falhou" if STATUS.call(handle, code) == 0
    code[0, 4].unpack1("L<")
  ensure
    CLOSE.call(handle) if handle && handle != 0
  end
end
