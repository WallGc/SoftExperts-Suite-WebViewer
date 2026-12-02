# COM mínimo via Fiddle: chamar métodos por índice de vtable (WV2ABI, gerado do
# WebView2.h oficial) e criar objetos-callback (handlers) implementados em Ruby.

require "fiddle"
require_relative "win32"
require_relative "wv2_abi"

module COM
  V = Fiddle::TYPE_VOIDP
  I = Fiddle::TYPE_INT
  S_OK = 0
  E_NOINTERFACE = -2_147_467_262 # 0x80004002
  IID_IUNKNOWN = "00000000-0000-0000-c000-000000000046"

  class Error < StandardError; end

  @fn_cache = {}
  @log = ->(msg) { warn(msg) }

  class << self
    attr_writer :log

    def log(msg) = @log.call(msg)

    def guid(str)
      h = str.delete("-")
      [h[0, 8].to_i(16)].pack("L<") + [h[8, 4].to_i(16)].pack("S<") + [h[12, 4].to_i(16)].pack("S<") +
        [h[16, 16]].pack("H*")
    end

    def read_ptr(addr) = Fiddle::Pointer.new(addr.to_i)[0, 8].unpack1("Q<")

    # Chama obj->method(args...) usando o índice da vtable da interface `iface`.
    # Retorna o HRESULT; lança COM::Error se falhar (a menos que soft: true).
    def call(obj, iface, method, types = [], *args, soft: false)
      raise Error, "#{iface}.#{method}: ponteiro nulo" if obj.to_i.zero?
      idx = WV2ABI::VTBL.fetch(iface).fetch(method)
      addr = read_ptr(read_ptr(obj) + idx * 8)
      fn = (@fn_cache[[addr, types]] ||= Fiddle::Function.new(addr, [V] + types, I))
      hr = fn.call(obj.to_i, *args)
      raise Error, format("%s.%s falhou: HRESULT 0x%08X", iface, method, hr & 0xFFFFFFFF) if hr.negative? && !soft
      hr
    end

    # Métodos "get_X(T* out)": devolve o valor lido do buffer de saída
    def get_ptr(obj, iface, method)
      out = out_buf
      call(obj, iface, method, [V], out)
      out[0, 8].unpack1("Q<")
    end

    def get_int(obj, iface, method)
      out = out_buf
      call(obj, iface, method, [V], out)
      out[0, 4].unpack1("l<")
    end

    def get_wstr(obj, iface, method)
      Win32.take_wstr(get_ptr(obj, iface, method))
    end

    def add_ref(obj) = obj.to_i.zero? ? 0 : call(obj, :ICoreWebView2, :AddRef, soft: true)
    def release(obj) = obj.to_i.zero? ? 0 : call(obj, :ICoreWebView2, :Release, soft: true)

    def query_interface(obj, iface)
      out = out_buf
      hr = call(obj, :ICoreWebView2, :QueryInterface, [V, V], guid(WV2ABI::IID.fetch(iface)), out, soft: true)
      hr.negative? ? 0 : out[0, 8].unpack1("Q<")
    end

    def out_buf
      b = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
      b[0, 8] = "\0".b * 8
      b
    end
  end

  # Objeto COM implementado em Ruby: IUnknown + Invoke(...).
  # Layout em memória: [ptr vtbl][refcount]  ;  vtbl = [QI, AddRef, Release, Invoke]
  # Os objetos ficam vivos para sempre (KEEP) — são poucos e o COM pode chamá-los a qualquer momento.
  class Callback
    KEEP = []

    def initialize(iface, invoke_types, &block)
      @iid = COM.guid(WV2ABI::IID.fetch(iface))
      @unk = COM.guid(IID_IUNKNOWN)
      @name = iface
      @block = block

      @qi = Fiddle::Closure::BlockCaller.new(I, [V, V, V]) do |this, riid, ppv|
        want = Fiddle::Pointer.new(riid.to_i)[0, 16]
        ok = want == @iid || want == @unk
        Fiddle::Pointer.new(ppv.to_i)[0, 8] = [ok ? this.to_i : 0].pack("Q<")
        ok ? S_OK : E_NOINTERFACE
      end
      @addref = Fiddle::Closure::BlockCaller.new(I, [V]) { |_| 2 }
      @release = Fiddle::Closure::BlockCaller.new(I, [V]) { |_| 1 }
      @invoke = Fiddle::Closure::BlockCaller.new(I, [V] + invoke_types) do |_this, *args|
        begin
          @block.call(*args)
        rescue Exception => e # nunca deixar exceção atravessar para o código nativo
          COM.log("ERRO em callback #{@name}: #{e.class}: #{e.message} | #{e.backtrace&.first(4)&.join(' <- ')}")
        end
        S_OK
      end

      @vtbl = Fiddle::Pointer.malloc(32)
      @vtbl[0, 32] = [@qi.to_i, @addref.to_i, @release.to_i, @invoke.to_i].pack("Q<4")
      @obj = Fiddle::Pointer.malloc(16)
      @obj[0, 16] = [@vtbl.to_i, 1].pack("Q<2")
      KEEP << self
    end

    def to_i = @obj.to_i

    # Handlers de evento padrão: Invoke(sender, args)
    def self.event(iface, &block) = new(iface, [V, V], &block)
  end
end
