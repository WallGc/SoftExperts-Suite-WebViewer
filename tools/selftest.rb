# Teste automático do navegador (abas, split, popups, opener, protocolos, mover aba)
# contra um servidor HTTP local de teste (127.0.0.1) — não acessa o SoftExpert.
#
#   ruby tools/selftest.rb
#
# Abre uma janela por alguns segundos, executa os cenários e imprime PASSOU/FALHOU.

require "socket"
require "tmpdir"
$stdout.sync = true
ROOT = File.expand_path("..", __dir__)
require File.join(ROOT, "lib/browser")
require File.join(ROOT, "lib/cdp_logger")
require File.join(ROOT, "lib/session_bridge")

# --background mantém todas as janelas deste processo ocultas e cancela menus nativos.
if ARGV.include?("--background")
  native_call = Win32.method(:call)
  Win32.define_singleton_method(:call) do |name, *args|
    if %i[ShowWindow SetForegroundWindow].include?(name)
      0
    else
      native_call.call(name, *args)
    end
  end
  Win32.define_singleton_method(:popup_menu) { |*| 0 }
end
# Estes cenários validam também o leitor HTML de reserva em computadores sem Word.
# A conversão nativa DOC/DOCX é exercitada separadamente em office-convert-test.rb.
native_target = OfficeConvert.method(:target_ext)
OfficeConvert.define_singleton_method(:target_ext) { |ext| ext == ".docx" ? nil : native_target.call(ext) }

# ------------------------------------------------------------ servidor HTTP de teste
PAGES = {
  "/softexpert/login" => '<title>SE Suite</title><script>window.SE={Data:{systemInfo:{"systemVersion":"3.0.0.203"}}};</script>',
  "/unsupported/login" => '<title>SE Suite</title><script>window.SE={Data:{systemInfo:{"systemVersion":"3.1.0"}}};</script>',
  "/home" => "<title>Home</title><h1>home</h1><iframe src='/frame'></iframe>",
  "/frame" => "<title>frame</title>frame",
  "/capture/doc.html" => "<title>Doc capturado</title>doc",
  "/blank.php" => "<title></title>",
  "/other.html" => "<title>x</title><script>document.title = window.opener ? 'opener-ok' : 'sem-opener'</script>",
  "/second" => "<title>Segunda</title>segunda"
}.freeze

# zip mínimo (sem compressão) para gerar .docx/.xlsx de teste sem gems
def mini_zip(files)
  out = "".b
  central = "".b
  files.each do |name, data|
    data = data.b
    crc = Zlib.crc32(data)
    head = [0x04034b50, 20, 0, 0, 0, 0, crc, data.bytesize, data.bytesize, name.bytesize, 0].pack("VvvvvvVVVvv")
    central << [0x02014b50, 20, 20, 0, 0, 0, 0, crc, data.bytesize, data.bytesize, name.bytesize, 0, 0, 0, 0, 0, out.bytesize]
               .pack("VvvvvvvVVVvvvvvVV") << name
    out << head << name << data
  end
  out + central + [0x06054b50, 0, 0, files.size, files.size, central.bytesize, out.bytesize, 0].pack("VvvvvVVv")
end

W_NS = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
DOCX = mini_zip(
  "[Content_Types].xml" => '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' \
                           '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' \
                           '<Default Extension="xml" ContentType="application/xml"/>' \
                           '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
  "_rels/.rels" => '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' \
                   '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
  "word/_rels/document.xml.rels" => '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"></Relationships>',
  "word/document.xml" => "<?xml version=\"1.0\"?><w:document #{W_NS}><w:body>" \
                         '<w:p><w:r><w:t>Procedimento de teste</w:t></w:r></w:p>' \
                         '<w:p><w:fldSimple w:instr=" DOCVARIABLE NMTITLE "><w:r><w:t>campo-vazio</w:t></w:r></w:fldSimple></w:p>' \
                         '<w:p><w:pPr><w:ind w:left="-2160"/></w:pPr><w:r><w:t>MARGEM ESQUERDA LEGIVEL</w:t></w:r></w:p>' \
                         '<w:tbl><w:tblPr><w:tblW w:w="15000" w:type="dxa"/><w:tblLayout w:type="fixed"/></w:tblPr>' \
                         '<w:tblGrid><w:gridCol w:w="7500"/><w:gridCol w:w="7500"/></w:tblGrid><w:tr>' \
                         '<w:tc><w:tcPr><w:tcW w:w="7500" w:type="dxa"/></w:tcPr><w:p><w:r><w:t>INICIO DA TABELA LARGA</w:t></w:r></w:p></w:tc>' \
                         '<w:tc><w:tcPr><w:tcW w:w="7500" w:type="dxa"/></w:tcPr><w:p><w:r><w:t>FIM DA TABELA LARGA</w:t></w:r></w:p></w:tc>' \
                         '</w:tr></w:tbl><w:sectPr><w:pgSz w:w="12240" w:h="15840"/>' \
                         '<w:pgMar w:top="1440" w:bottom="1440" w:left="1440" w:right="1440"/></w:sectPr>' \
                         "</w:body></w:document>"
)
XLSX = mini_zip(
  "[Content_Types].xml" => '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' \
                           '<Default Extension="xml" ContentType="application/xml"/></Types>',
  "xl/workbook.xml" => '<?xml version="1.0"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" ' \
                       'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>' \
                       '<sheet name="Plan1" sheetId="1" r:id="rId1"/><sheet name="Resumo" sheetId="2" r:id="rId2"/></sheets></workbook>',
  "xl/_rels/workbook.xml.rels" => '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' \
                                  '<Relationship Id="rId1" Type="ws" Target="worksheets/sheet1.xml"/>' \
                                  '<Relationship Id="rId2" Type="ws" Target="worksheets/sheet2.xml"/></Relationships>',
  "xl/sharedStrings.xml" => '<?xml version="1.0"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">' \
                            "<si><t>Nome</t></si><si><t>Valor</t></si><si><t>Parafuso</t></si></sst>",
  "xl/styles.xml" => '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">' \
                     '<numFmts count="1"><numFmt numFmtId="164" formatCode="00000000"/></numFmts>' \
                     '<fonts count="1"><font><name val="Arial"/><b/><sz val="14"/><color rgb="FF003399"/></font></fonts>' \
                     '<fills count="1"><fill><patternFill patternType="solid"><fgColor rgb="FFFFFF00"/></patternFill></fill></fills>' \
                     '<cellXfs count="7"><xf numFmtId="0"/><xf numFmtId="3"/><xf numFmtId="2"/>' \
                     '<xf numFmtId="164"/><xf numFmtId="10"/><xf numFmtId="14"/>' \
                     '<xf numFmtId="0"><alignment horizontal="center" vertical="center" wrapText="1"/></xf></cellXfs></styleSheet>',
  "xl/worksheets/sheet1.xml" => '<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cols><col min="1" max="1" width="25"/></cols><sheetData>' \
                                '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>' \
                                '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2"><v>1234.5</v></c></row>' \
                                '<row r="3"><c r="A3"><v>13000222</v></c><c r="B3" s="1"><v>13000222</v></c>' \
                                '<c r="C3" s="2"><v>1234.5</v></c><c r="D3" s="3"><v>222</v></c>' \
                                '<c r="E3" s="4"><v>0.125</v></c><c r="F3" s="5"><v>45658</v></c>' \
                                '<c r="G3" t="inlineStr"><is><t>0013000222</t></is></c></row>' \
                                '<row r="4" ht="36"><c r="A4" s="6" t="inlineStr"><is><t>TEXTO MESCLADO</t></is></c></row>' \
                                '<row r="6" hidden="1"><c r="A6" t="inlineStr"><is><t>OCULTO</t></is></c></row>' \
                                '</sheetData><mergeCells><mergeCell ref="A4:B5"/></mergeCells></worksheet>',
  "xl/worksheets/sheet2.xml" => '<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>' \
                                '<row r="1"><c r="A1" t="inlineStr"><is><t>Total geral</t></is></c></row></sheetData></worksheet>'
)

PACKAGE = mini_zip({ "primeiro.txt" => "Primeiro arquivo", "primeiro.ini" => "auxiliar", "planilha.xlsx" => XLSX, "geral.INI" => "auxiliar" })

def jnlp_for(arquivo)
  args = ["-arquivo=#{arquivo}", "-notifyURL=#{BASE}/notify", "-auditURL=#{BASE}/audit", "-checkin=#{BASE}/checkin?cdfile=1",
          "-tempCleanerUrl=#{BASE}/cleaner", "-isutf8=0", "-disableprint=2", "-permission=2"]
  "<jnlp><application-desc main-class=\"com.se.app.FileLoader\">" +
    args.map { |a| "<argument>#{[a].pack('m0')}</argument>" }.join + "</application-desc></jnlp>"
end

HITS = Queue.new # caminhos pedidos ao servidor (para conferir avisos/checkin)
server = TCPServer.new("127.0.0.1", 0)
HTTP_PORT = server.addr[1]
BASE = "http://127.0.0.1:#{HTTP_PORT}"
# lançador no formato do SoftExpert: URIRegister-<base64 do link .jnlp>$.exe
EXE_NAME = "URIRegister-#{["#{BASE}/doc/teste"].pack('m0').tr('+/', '-_')}$.exe"
JNLP = "<jnlp codebase=\"#{BASE}/doc\"><application-desc main-class=\"br.SeViewer\">" \
       "<argument>#{['-se-authentication-token=abcdef1234567890'].pack('m0')}</argument>" \
       "<argument>#{['-paramExe="visualizador.exe" "doc.pdf"'].pack('m0')}</argument></application-desc></jnlp>"
Thread.new do
  loop do
    c = server.accept
    Thread.new(c) do |s|
      line = s.gets.to_s
      while (l = s.gets) && l != "\r\n"; end
      full = line.split[1].to_s
      HITS << full
      path = full.split("?").first
      reader_files = {
        "/package.zip" => ["application/zip", PACKAGE, "documentos.zip"],
        "/temp/package.zip" => ["application/zip", PACKAGE],
        "/doc/leitor-pacote.jnlp" => ["application/x-java-jnlp-file", jnlp_for("#{BASE}/temp/package.zip")],
        "/launcher-doc.exe" => ["application/octet-stream", "MZ-lancador-doc",
                                "URIRegister-#{["#{BASE}/doc/leitor-doc"].pack('m0').tr('+/', '-_')}$.exe"],
        "/launcher-xlsx.exe" => ["application/octet-stream", "MZ-lancador-xlsx",
                                 "URIRegister-#{["#{BASE}/doc/leitor-xlsx"].pack('m0').tr('+/', '-_')}$.exe"],
        "/doc/leitor-doc.jnlp" => ["application/x-java-jnlp-file", jnlp_for("#{BASE}/temp/doc1.docx.gz")],
        "/doc/leitor-xlsx.jnlp" => ["application/x-java-jnlp-file", jnlp_for("#{BASE}/temp/plan1.xlsx.gz")],
        "/temp/doc1.docx.gz" => ["application/x-gzip", Zlib.gzip(DOCX)],
        "/temp/doc1.exp" => ["text/plain", "\"NMTITLE\" \"T\xEDtulo vindo do SoftExpert\"\r\n\"IDDOCUMENT\" \"PRC-001\"\r\n".b],
        "/temp/plan1.xlsx.gz" => ["application/x-gzip", Zlib.gzip(XLSX)],
        "/doc/leitor-docantigo.jnlp" => ["application/x-java-jnlp-file", jnlp_for("#{BASE}/temp/antigo.doc.gz")],
        "/doc/leitor-xlsantigo.jnlp" => ["application/x-java-jnlp-file", jnlp_for("#{BASE}/temp/antigo.xls.gz")],
        "/temp/antigo.doc.gz" => ["application/x-gzip", Zlib.gzip(File.binread(File.join(ROOT, "tools/fixtures/teste.doc")))],
        "/temp/antigo.exp" => ["text/plain", "\"NMTITLE\" \"T\xEDtulo vindo do SoftExpert\"\r\n".b],
        "/temp/antigo.xls.gz" => ["application/x-gzip", Zlib.gzip(File.binread(File.join(ROOT, "tools/fixtures/teste.xls")))],
        "/notify" => ["text/plain", "ok"], "/audit" => ["text/plain", "ok"],
        "/checkin" => ["text/plain", "ok"], "/cleaner" => ["text/plain", "ok"]
      }
      if (rf = reader_files[path])
        ctype, body, fname = rf
        disp = fname ? "Content-Disposition: attachment; filename=\"#{fname}\"\r\n" : ""
        header = "HTTP/1.1 200 OK\r\nContent-Type: #{ctype}\r\n#{disp}Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n"
        s.write(header.b)
        s.flush
        sleep 1.2 if ["/package.zip", "/temp/package.zip"].include?(path)
        s.write(body.b)
        next s.close
      end
      if path == "/launcher.exe"
        body = "MZ-falso-nao-executavel"
        s.write("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n" \
                "Content-Disposition: attachment; filename=\"#{EXE_NAME}\"\r\n" \
                "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        next s.close
      end
      if path == "/doc/teste.jnlp"
        s.write("HTTP/1.1 200 OK\r\nContent-Type: application/x-java-jnlp-file\r\n" \
                "Content-Length: #{JNLP.bytesize}\r\nConnection: close\r\n\r\n#{JNLP}")
        next s.close
      end
      body = PAGES[path] || "<title>404</title>nada"
      s.write("HTTP/1.1 #{PAGES[path] ? 200 : 404} OK\r\nContent-Type: text/html; charset=utf-8\r\n" \
              "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      s.close
    rescue StandardError
      nil
    end
  end
end

# ------------------------------------------------------------ app em modo teste
tmp = Dir.mktmpdir("sesuite-selftest-")
DocReader.send(:remove_const, :ROOT)
DocReader.const_set(:ROOT, File.join(tmp, "leitor"))
SuiteSite.load(tmp)
Settings.load([])
Settings.config["Capture Paths"] = ["/capture/"]
Settings.load_split_sizes(File.join(tmp, "split_sizes.json"))
Settings.load_permissions(File.join(tmp, "permissions.json"))
Settings.save_permission("#{BASE}/home", "localizacao", "deny") # decisão já salva: não pode perguntar
Settings.load_prefs(File.join(tmp, "preferences.json"))
log = LogWriter.new(File.join(tmp, "logs"), console: false, files: true)
COM.log = ->(m) { log.line("COM", "--", m); warn "COM: #{m}" }

port = TCPServer.new("127.0.0.1", 0).then { |s| p = s.addr[1]; s.close; p }
ENV["WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"] = "--remote-debugging-port=#{port} --disable-popup-blocking"

UI.init(File.join(ROOT, "icon.ico"), ->(m) { warn "UI: #{m}" })
app = BrowserApp.new(log: log, chrome_html: File.read(File.join(ROOT, "lib/chrome.html"), encoding: "UTF-8"),
                     wait_ready: true)
externals = []
app.define_singleton_method(:open_external) { |url| externals << url } # não abre nada de verdade
word_launched = []
app.define_singleton_method(:launch_word) { |path| word_launched << path; 33 } # não abre Word de verdade
launched = []
app.define_singleton_method(:launch_file) { |path, **| launched << path; nil } # não executa nada de verdade
DocReader.setup(File.join(ROOT, "lib", "viewer"))
app.reader_on = true
app.reader_cookies = ->(_url) { "" }
app.trace_exe = true # rastreio do .exe ligado (como --trace-exe)
app.trace_dir = File.join(tmp, "logs", "urigeneric")

results = []
check = lambda do |name, ok, detail = nil|
  results << [name, ok]
  puts "#{ok ? 'PASSOU' : 'FALHOU'}  #{name}#{detail && !ok ? "  (#{detail})" : ''}"
end

def on_ui(timeout = 10, &blk)
  q = Queue.new
  UI.post { q << (begin; [blk.call, nil]; rescue Exception => e; [nil, e]; end) }
  val, err = q.pop(timeout: timeout)
  raise err if err
  val
end

def wait_until(timeout = 10)
  deadline = Time.now + timeout
  until Time.now > deadline
    v = on_ui { yield }
    return v if v
    sleep 0.15
  end
  nil
end

runner = Thread.new do
  Thread.current.report_on_exception = false
  begin
    win = wait_until(20) { app.windows.first }
    check.("janela + ambiente WebView2 criados", !win.nil?)
    raise "sem janela" unless win

    setup_tab = wait_until(15) { t = win.tabs.first; t if t&.left && !t.left.data[:loading] && t.left.source == SuiteSite::SETUP_URL }
    check.("primeira abertura pede endereco do SE Suite", !setup_tab.nil? && !SuiteSite.configured?)
    raise "sem configuracao inicial" unless setup_tab
    on_ui { setup_tab.left.execute_script("document.getElementById('url').value = 'javascript:alert(1)'; document.getElementById('setup').requestSubmit()") }
    sleep 0.4
    check.("configuracao inicial rejeita URL invalida", !SuiteSite.configured? && !File.file?(File.join(tmp, SuiteSite::FILE_NAME)))
    on_ui { setup_tab.left.execute_script("document.getElementById('url').value = #{JSON.generate("#{BASE}/softexpert/login?page=home")}; document.getElementById('setup').requestSubmit()") }
    check.("configuracao inicial salva link normalizado localmente", !!wait_until(5) { SuiteSite.base_url == "#{BASE}/softexpert" && File.file?(File.join(tmp, SuiteSite::FILE_NAME)) })
    # Aguarda o redirecionamento assíncrono do setup antes da navegação do cenário.
    wait_until(10) { setup_tab.left.source == SuiteSite.homepage && !setup_tab.left.data[:loading] }
    on_ui { win.navigate_current("#{BASE}/home") }
    tab1 = wait_until(15) { t = win.tabs.first; t if t&.left && !t.left.data[:loading] && t.left.source.end_with?("/home") }
    check.("aba inicial carregou #{BASE}/home", !tab1.nil?, on_ui { win.tabs.first&.left&.source })
    raise "sem aba" unless tab1
    check.("título da aba vem da página", wait_until(5) { tab1.title == "Home" }, on_ui { tab1.title })
    check.("zoom 0.8 aplicado", (on_ui { tab1.left.zoom } - 0.8).abs < 0.01, on_ui { tab1.left.zoom })
    on_ui { tab1.left.execute_script("window.chrome.webview.postMessage({type:'suite_setup',action:'save',url:'https://unexpected.example.test'})") }
    sleep 0.3
    check.("pagina do site nao pode alterar servidor configurado", SuiteSite.base_url == "#{BASE}/softexpert" && JSON.parse(File.read(File.join(tmp, SuiteSite::FILE_NAME)))["base_url"] == "#{BASE}/softexpert")

    # ---- menus na barra de abas + tema do Windows
    chrome = on_ui { win.instance_variable_get(:@chrome) }
    probe = Queue.new
    on_ui do
      chrome.execute_script(<<~JS) { |v| probe << v }
        JSON.stringify({ menus: [...document.querySelectorAll('.menu-btn')].map(b => b.textContent),
                         bar: getComputedStyle(document.documentElement).getPropertyValue('--bar').trim(),
                         dark: matchMedia('(prefers-color-scheme: dark)').matches })
      JS
    end
    info = JSON.parse(probe.pop(timeout: 5) || "{}")
    check.("botão fixo Configurações antes dos menus Opções/Atalhos", info["menus"] == %w[Configurações Opções Atalhos], info["menus"].inspect)
    dark = Win32.system_dark?
    check.("barra de abas segue o tema do Windows (#{dark ? 'escuro' : 'claro'})",
           info["dark"] == dark && info["bar"] == (dark ? "#2b2d30" : "#f3f3f3"), info.inspect)
    menus = on_ui { win.menu_items }
    urls = menus.flat_map { |_, items| items.compact.map { |item| Array(item[1])[1] } }.compact
    check.("Atalhos substitui Documento e Workflow", menus.map(&:first) == ["Opções", "Atalhos"])
    check.("sete atalhos conferidos nos logs", Settings.shortcuts.map { |link| link["label"][/\(([A-Z]+\d+)\)/, 1] } == %w[DC010 WF003 WF022 PL001 TR009 TR007 TR012])
    check.("atalhos: Ctrl+n substitui e Ctrl+Alt+n abre nova aba", on_ui { win.menu_items.last.last.first(2).map(&:last) } == [[:navigate_current, Settings.shortcuts[0]["url"]], [:new_tab, Settings.shortcuts[0]["url"]]])
    # ---- duas linhas: menus+atalhos (y 0..32) e abas (y 32..70); conteúdo começa abaixo
    on_ui do
      chrome.execute_script(<<~JS) { |v| probe << v }
        JSON.stringify({ top: document.getElementById('top-bar').getBoundingClientRect().top,
                         tabs: document.getElementById('tabs-bar').getBoundingClientRect().top,
                         tabsBottom: document.getElementById('tabs-bar').getBoundingClientRect().bottom,
                         menusInTop: !!document.querySelector('#top-bar .menu-btn'),
                         tabsInTabsBar: !!document.querySelector('#tabs-bar .tab-item'),
                         icons: [...document.querySelectorAll('#top-bar svg')].map(s => s.parentElement.textContent),
                         centers: [...document.querySelectorAll('#top-bar button')].filter(b => b.getClientRects().length).map(b => { const r = b.getBoundingClientRect(); return Math.round(r.top + r.height / 2); }),
                         rightGap: innerWidth - document.querySelector('#shortcuts').getBoundingClientRect().right,
                         shortcuts: [...document.querySelectorAll('#shortcuts .sc-btn')].map(b => b.textContent) })
      JS
    end
    rows = JSON.parse(probe.pop(timeout: 5) || "{}")
    check.("1ª linha = menus+atalhos, 2ª linha = abas",
           rows["top"].to_f.zero? && rows["tabs"].to_f.round == 32 && rows["tabsBottom"].to_f.round == 70 &&
           rows["menusInTop"] && rows["tabsInTabsBar"], rows.inspect)
    check.("1ª linha: ícones só em Atualizar/Abrir no navegador e tudo alinhado na mesma altura",
           rows["icons"] == ["Atualizar", "Abrir no navegador"] && rows["centers"].uniq.size == 1, rows.inspect)
    check.("Atualizar / Abrir no navegador no canto direito",
           rows["shortcuts"] == ["Atualizar", "Abrir no navegador"] && rows["rightGap"].to_f < 12, rows.inspect)
    content_top = on_ui { win.content_rect[1] }
    check.("conteúdo da aba começa abaixo das duas linhas", content_top == (70 * win.scale).round, content_top)
    # ---- "Abrir no navegador" depende da extensão: visível, opaco e com tooltip até configurar
    open_button = "[...document.querySelectorAll('.sc-btn')].find(b => b.textContent === 'Abrir no navegador')"
    disabled = Queue.new
    on_ui do
      chrome.execute_script(<<~JS) { |v| disabled << v }
        (() => { const b = #{open_button}; b.dispatchEvent(new MouseEvent('mouseenter'));
          const tip = document.getElementById('sc-tip');
          return JSON.stringify({ cls: b.className, opacity: getComputedStyle(b).opacity, tip: tip.classList.contains('show'),
            text: tip.textContent.replace(/\s+/g, ' ').trim(), tipTop: tip.offsetTop }); })()
      JS
    end
    state = JSON.parse(disabled.pop(timeout: 5) || "{}")
    check.("sem extensão: Abrir no navegador fica opaco, com tooltip sobre a linha das abas",
           state["cls"].to_s.include?("is-disabled") && state["tip"] && state["text"].include?("Requer a extensão") &&
           state["tipTop"].to_f.between?(32, 40), state.inspect)
    check.("sem extensão: menu Opções desabilita Abrir no Navegador Padrão", on_ui { win.command_enabled(:open_in_browser) } == false)
    on_ui { chrome.execute_script("#{open_button}.click()") }
    settings_open = wait_until(10) { app.settings_window&.view }
    check.("sem extensão: clicar leva à janela Configurações", !!settings_open && externals.none? { |u| u.end_with?("/home") }, externals.inspect)
    on_ui { app.settings_window&.close }
    app.update_extension_state([{ host: true, state: "connected" }])
    check.("com extensão configurada: botão volta ao normal", !!wait_until(5) { app.extension_ready? && win.command_enabled(:open_in_browser) })
    sleep 0.3
    on_ui { chrome.execute_script("#{open_button}.click()") }
    check.("clicar num atalho executa o comando", wait_until(5) { externals.any? { |u| u.end_with?("/home") } }, externals.inspect)

    # ---- iframe: botão fixo e item de menu só quando a página tem iframe
    check.("iframe detectado na página habilita Iframe no Navegador",
           !!wait_until(8) { win.active_iframe_src.to_s.end_with?("/frame") && win.command_enabled(:iframe_in_browser) },
           on_ui { win.active_iframe_src })
    floating = Queue.new
    on_ui do
      tab1.left.execute_script("(() => { const h = document.querySelector('sesuite-iframe-action'); return !!h && getComputedStyle(h).display === 'block' && getComputedStyle(h).position === 'fixed'; })()") { |v| floating << v }
    end
    check.("botão fixo de iframe aparece no canto da página", floating.pop(timeout: 5) == true)
    externals.clear
    on_ui { win.run_command(:iframe_in_browser) }
    check.("Iframe no Navegador abre o endereço do iframe", !!wait_until(5) { externals.any? { |u| u.end_with?("/frame") } }, externals.inspect)
    plain = on_ui { win.new_tab("#{BASE}/second") }
    loaded = wait_until(10) { plain.left && !plain.left.data[:loading] && plain.left.source.end_with?("/second") }
    on_ui { win.switch_tab(plain.id) }
    sleep 0.6
    check.("página sem iframe: Iframe no Navegador desabilitado", !!loaded && on_ui { win.command_enabled(:iframe_in_browser) } == false)
    on_ui { win.close_tab(plain.id); win.switch_tab(tab1.id) }

    UI.post { win.show_menu("Documento", 60, 30) } # modal: fecha sozinho com WM_CANCELMODE
    sleep 0.8
    Win32.call(:PostMessageW, win.hwnd, 0x001F, 0, 0)
    check.("menu suspenso nativo abre e fecha sem travar", (on_ui(5) { true } rescue false))

    on_ui { tab1.left.execute_script("var actionButton = document.createElement('button'); actionButton.textContent = 'Abrir dados'; document.body.appendChild(actionButton); actionButton.click()") }
    check.("Abrir dados: Aguarde aparece antes de o servidor responder", wait_until(5) { app.reader_waiting?(win) })
    on_ui { tab1.left.execute_script("window.open('/capture/doc.html', 'cap')") }
    ok = wait_until(10) { tab1.right && tab1.right.source.include?("/capture/doc.html") }
    check.("popup para Capture Path abre no painel direito (split)", !!ok, on_ui { [tab1.right&.source, win.tabs.size] })
    check.("Abrir dados: Aguarde encerra quando o painel termina de carregar", wait_until(5) { !app.reader_waiting?(win) })

    on_ui { tab1.left.execute_script("var w = window.open('/blank.php', 'stealth_1'); setTimeout(() => { w.location = '/other.html' }, 300)") }
    tab2 = wait_until(10) { win.tabs.find { |t| t != tab1 && t.left&.source.to_s.include?("/other.html") } }
    check.("popup blank.php -> outra URL vira nova aba", !tab2.nil?, on_ui { win.tabs.map { |t| t.left&.source } })
    if tab2
      check.("popup mantém window.opener", wait_until(5) { tab2.title == "opener-ok" }, on_ui { tab2.title })
    end

    on_ui { tab1.right&.execute_script("window.close()") }
    check.("window.close() no painel direito fecha o split", wait_until(8) { tab1.right.nil? }, on_ui { tab1.right&.source })

    n = on_ui { win.tabs.size }
    on_ui { win.new_tab("#{BASE}/second") }
    t3 = wait_until(10) { win.tabs.find { |t| t.left&.source.to_s.end_with?("/second") } }
    check.("nova aba (Ctrl+Shift+N / menu) abre URL", !t3.nil?)
    on_ui { win.close_tab(t3.id) } if t3
    check.("fechar aba", wait_until(5) { win.tabs.size == n }, on_ui { win.tabs.size })

    on_ui { tab1.left.execute_script("location.href = 'urigeneric:teste123'") }
    check.("urigeneric: interceptado e enviado ao sistema", wait_until(5) { externals.include?("urigeneric:teste123") }, externals.inspect)

    on_ui { tab1.left.execute_script("location.href = '/launcher.exe'") }
    exe = wait_until(10) { launched.first }
    check.(".exe baixado sozinho em %TEMP%\\urigeneric_* e executado",
           exe && exe.include?("urigeneric_") && File.read(exe) == "MZ-falso-nao-executavel", launched.inspect)
    copies = nil
    wait_until(15) do
      copies = Dir[File.join(tmp, "logs", "urigeneric", "*")]
      copies.any? { |f| f.end_with?("$.exe") } && copies.any? { |f| f.end_with?("teste.jnlp") }
    end
    check.("rastreio: cópia do .exe e do .jnlp guardadas em logs/urigeneric",
           copies.any? { |f| f.end_with?("$.exe") } && copies.any? { |f| f.end_with?("teste.jnlp") }, copies.inspect)

    # ---- permissões: decisão salva é aplicada sem perguntar
    # (o Chromium só pede permissão para a aba visível, por isso ativa a tab1 antes)
    on_ui { win.switch_tab(tab1.id) }
    on_ui do
      tab1.left.execute_script(<<~JS)
        navigator.geolocation.getCurrentPosition(() => { document.title = 'geo-permitida' },
                                                 (e) => { document.title = 'geo-erro-' + e.code })
      JS
    end
    t0 = Time.now
    geo = wait_until(10) { tab1.title == "geo-erro-1" }
    log.line("TESTE", "--", format("geolocalização respondeu em %.1fs", Time.now - t0))
    check.("permissão salva (localização bloqueada) aplicada sem perguntar", geo, on_ui { tab1.title })

    # ---- leitor de documentos no app (no lugar do .exe/Word/Excel)
    hit_log = []
    hits = -> { hit_log << HITS.pop until HITS.empty?; hit_log }
    eval_in = lambda do |view, js|
      q = Queue.new
      on_ui { view.execute_script(js) { |v| q << v } }
      q.pop(timeout: 5)
    end
    update_state = AppUpdate.method(:state)
    update_start = AppUpdate.method(:start)
    update_requests = Queue.new
    begin
      AppUpdate.define_singleton_method(:state) { { status: "available", version: "9.9.9", busy: false } }
      AppUpdate.define_singleton_method(:start) { |**options| update_requests << options; true }
      on_ui { win.sync_chrome }
      update_button = eval_in.(chrome, <<~JS)
        (() => {
          const button = document.getElementById('btn-app-update'), mode = document.getElementById('mode-btn');
          return !button.classList.contains('hidden') && !button.disabled && button.textContent === 'Atualizar aplicativo' &&
            button.getBoundingClientRect().right <= mode.getBoundingClientRect().left &&
            mode.getBoundingClientRect().left - button.getBoundingClientRect().right <= 20;
        })()
      JS
      check.("atualização disponível: botão aparece antes de Fast no local marcado", update_button)
      eval_in.(chrome, "document.getElementById('btn-app-update').click()")
      requested = update_requests.pop(timeout: 5)
      check.("botão de atualização solicita instalação com confirmação", requested == { interactive: true, install: true })
      AppUpdate.define_singleton_method(:state) { { status: "ready", version: "9.9.9", busy: false } }
      on_ui { win.sync_chrome }
      check.("atualização concluída: comunica que é preciso reabrir o app", eval_in.(chrome, "document.getElementById('btn-app-update').disabled && document.getElementById('btn-app-update').textContent === 'Atualização pronta' && document.getElementById('btn-app-update').title.includes('abra novamente')"))
    ensure
      on_ui { app.update_window&.close }
      AppUpdate.define_singleton_method(:state, update_state)
      AppUpdate.define_singleton_method(:start, update_start)
      on_ui { win.sync_chrome }
    end
    option_items = MainWindow::MENU.assoc("Opções").last.compact
    check.("Opções: configurações foram para a janela Configurações",
           option_items.none? { |item| %i[toggle_reader clear_permissions extensions suite_setup app_update].include?(item[1]) } &&
           option_items.any? { |item| item[1] == :settings })
    original_setup = app.extension_setup
    fake_setup = Object.new
    attempts = Queue.new
    fake_rows = [{ id: "chrome", label: "Google Chrome", state: "connected", status: "Instalada e sincronizando",
                   host: true, detected: true, firefox: false, path: File.join(tmp, "fake-extension"), url: "chrome://extensions/" }]
    fake_setup.define_singleton_method(:bridge=) { |_| }
    fake_setup.define_singleton_method(:handle) do |message|
      attempts << message["action"] if message["action"] == "install"
      response = { type: "extensions", request: message["request"], ok: true, browsers: fake_rows }
      response[:installed] = { path: fake_rows.first[:path] } if message["action"] == "install"
      response
    end
    app.extension_setup = fake_setup
    ai_calls = Queue.new
    fake_ai_setup = Object.new
    ai_clients = %w[claude chatgpt openbot].map { |id| { id: id, configured: true, connected: false } }
    fake_ai_setup.define_singleton_method(:handle) do |message|
      ai_calls << message["action"]
      if message["action"] == "disconnect"
        ai_clients.find { |client| client[:id] == message["client"] }[:configured] = false
      end
      { clients: ai_clients,
        session: { state: "not_checked", message: "Sessão ainda não verificada." } }
    end
    fake_ai_engine = Object.new
    fake_ai_engine.define_singleton_method(:call) do |tool, arguments|
      ai_calls << tool
      if tool == "verificar_sessao"
        { ok: false, session: { state: "expired", message: "A sessão expirou. Entre novamente no WebViewer." }, error: { code: "SESSION_EXPIRED", message: "A sessão expirou. Entre novamente no WebViewer." } }
      else
        { ok: true, session: { state: "active", message: "Sessão confirmada pelo SE Suite." }, data: { documentos: [{ document_ref: "a" * 32, identificador: "DOC-001", titulo: "Teste seguro", revisao: "01", autor: "Autor" }], proximo_offset: nil } }
      end
    end
    app.ai_setup, app.ai_engine = fake_ai_setup, fake_ai_engine
    on_ui { win.run_command([:settings, "extensao"]) }
    settings_view = wait_until(10) { v = app.settings_window&.view; v if v && v.source.start_with?(SettingsWindow::URL) }
    page_ready = false
    30.times do
      page_ready = settings_view && eval_in.(settings_view, "!document.getElementById('extensao').hidden && document.querySelector('.state')?.textContent === 'Instalada e sincronizando'")
      break if page_ready
      sleep 0.1
    end
    check.("configurações: janela própria abre na seção da extensão com diagnóstico do app", page_ready)
    if settings_view
      eval_in.(tab1.left, "window.chrome.webview.postMessage({type:'extensions',action:'install',browser:'chrome'})")
      sleep 0.2
      check.("extensão: página do site não pode acionar instalação", attempts.empty?)
      eval_in.(settings_view, "document.querySelector('.browser button').click()")
      guide_ready = false
      30.times do
        guide_ready = eval_in.(settings_view, "!document.getElementById('guide').hidden && document.getElementById('path').textContent.includes('fake-extension')")
        break if guide_ready
        sleep 0.1
      end
      check.("extensão: preparação mostra passos e caminho para concluir no navegador", guide_ready && !attempts.empty?)
      address = eval_in.(settings_view, "document.querySelector('nav a[data-section=geral]').click(); document.getElementById('site-url').value")
      check.("configurações: seção Geral mostra o endereço salvo", address == "#{BASE}/softexpert", address.inspect)
      eval_in.(settings_view, "document.getElementById('site-url').value = #{JSON.generate("#{BASE}/unsupported")}; document.getElementById('site-form').requestSubmit()")
      rejected = false
      40.times do
        rejected = eval_in.(settings_view, "!document.getElementById('site-save').disabled && document.getElementById('site-msg').textContent.includes('somente à versão 3.0.x')")
        break if rejected
        sleep 0.1
      end
      check.("configurações: servidor fora da versão 3.0.x é bloqueado sem substituir endereço", rejected && SuiteSite.base_url == "#{BASE}/softexpert")
      eval_in.(settings_view, "document.getElementById('site-url').value = #{JSON.generate("#{BASE}/softexpert")}")
      eval_in.(settings_view, "document.querySelector('nav a[data-section=atalhos]').click()")
      navigation_ui = eval_in.(settings_view, "document.querySelectorAll('#shortcut-rows .shortcut-row').length === 7 && !document.getElementById('atalhos').hidden && document.getElementById('capture-paths').value.includes('/capture/')")
      check.("configurações: sete atalhos editáveis e listas dos dois splits", navigation_ui)
      eval_in.(settings_view, "document.getElementById('secondary-paths').value = '/secondary-test'; document.getElementById('navigation-form').requestSubmit()")
      check.("configurações: formulário salva regras de split em uso", wait_until(5) { Settings.secondary_paths == ['/secondary-test'] })
      Settings.save_pref("secondary_paths", [])
      eval_in.(tab1.left, "window.chrome.webview.postMessage({type:'ai',action:'connect',client:'chatgpt'})")
      sleep 0.1
      check.("IA: página do site não pode instalar conector", ai_calls.empty?)
      eval_in.(settings_view, "document.querySelector('nav a[data-section=ia]').click()")
      wait_script = lambda do |script|
        value = nil
        40.times do
          value = eval_in.(settings_view, script)
          break if value
          sleep 0.1
        end
        value
      end
      ai_ready = wait_script.("!document.getElementById('ia').hidden && document.getElementById('ai-clients').textContent.includes('aguardando o aplicativo')")
      check.("IA: integração configurada aguarda comunicação real antes de mostrar conectada", !!ai_ready,
        eval_in.(settings_view, "JSON.stringify({msg:document.getElementById('ai-msg').textContent,clients:document.getElementById('ai-clients').textContent})"))
      eval_in.(settings_view, "document.getElementById('ai-test').click()")
      ai_expired = wait_script.("document.getElementById('ai-session').textContent.includes('sessão expirou') && !document.getElementById('ai-test').disabled")
      check.("IA: teste de sessão orienta login sem travar interface", !!ai_expired, eval_in.(settings_view, "document.getElementById('ai-session').textContent"))
      icon = wait_script.("document.querySelector('.ai-icon img[src=\"brands/openbot.svg\"]').naturalWidth > 0")
      check.("IA: WebView2 carrega o ícone OpenBot da pasta do DocReader", !!icon)
      %w[claude chatgpt openbot].each do |client|
        disconnect = "document.getElementById('ai-#{client}-disconnect')"
        eval_in.(settings_view, "#{disconnect}.focus(); #{disconnect}.click()")
        focused = wait_script.("#{disconnect}.disabled && document.activeElement.id === 'ai-#{client}-connect'")
        check.("IA: desconectar #{client} devolve foco à ação do mesmo cartão", !!focused)
      end
      on_ui { app.settings_window.close }
      check.("configurações: janela fecha sem afetar as abas", !!wait_until(5) { app.settings_window.nil? && win.tabs.include?(tab1) })
    end
    app.extension_setup = original_setup
    app.ai_setup = app.ai_engine = nil
    choose_open = lambda do |view, button_id, choice|
      on_ui { view.data[:win].sync_chrome }
      30.times do
        break if eval_in.(view, "document.getElementById(#{button_id.to_json})?.getAttribute('aria-haspopup') === 'menu'")
        sleep 0.1
      end
      native_popup = Win32.method(:popup_menu)
      opened = Queue.new
      begin
        Win32.define_singleton_method(:popup_menu) { |*| opened << true; choice }
        eval_in.(view, "document.getElementById(#{button_id.to_json}).click()")
        raise "menu não abriu" unless opened.pop(timeout: 5)
        on_ui { true } # ação do menu processada antes de restaurar o método
      ensure
        Win32.define_singleton_method(:popup_menu, native_popup)
      end
    end
    download_from = lambda do |view, button_id, expected, label, extension|
      path = File.join(tmp, "download-#{label}#{extension}")
      dialog = Win32.method(:save_file_dialog)
      suggested_name = nil
      begin
        Win32.define_singleton_method(:save_file_dialog) { |_owner, name, *_| suggested_name = name; path }
        20.times do
          break if eval_in.(view, "!document.getElementById(#{button_id.to_json}).disabled")
          sleep 0.1
        end
        eval_in.(view, "document.getElementById(#{button_id.to_json}).click()")
        check.("Fast: botão Baixar salva original #{label}", wait_until(5) { File.file?(path) } && File.binread(path) == expected && File.extname(suggested_name) == extension, suggested_name)
      ensure
        Win32.define_singleton_method(:save_file_dialog, dialog)
      end
    end
    # Cookies fictícios via CDP; não navega para o SoftExpert nem usa dados reais.
    sample = { name: "sesuite_bridge_test", value: "app-fake", url: SuiteSite.origin + "/softexpert",
               path: "/softexpert", secure: true, httpOnly: true, sameSite: "Strict" }
    $cdp.call("Storage.setCookies", { cookies: [sample, { name: "unrelated", value: "keep", url: "https://other.example/" }] })
    cookie_store = SessionBridge::CdpStore.new($cdp)
    broker = SessionBridge::Coordinator.new(cookie_store)
    edge = cookie_store.snapshot.map { |c| c.merge("value" => "edge-fake") }
    response = broker.exchange("client" => "selftest-edge-profile", "cookies" => edge)
    actual = cookie_store.snapshot.first
    check.("sessão Edge: CDP importa cookies preservando HttpOnly/Secure/SameSite/caminho", actual && actual["value"] == "edge-fake" && actual["httpOnly"] && actual["secure"] && actual["sameSite"] == "strict" && actual["path"] == "/softexpert" && actual["hostOnly"])
    $cdp.persist_session_cookies(except_hosts: [SuiteSite.host])
    persisted = $cdp.call("Storage.getCookies").dig("result", "cookies")
    check.("sessão Edge: persistência não estende a validade dos cookies compartilhados", cookie_store.snapshot.first["session"] && persisted.any? { |c| c["name"] == "unrelated" && !c["session"] })
    $cdp.call("Storage.setCookies", { cookies: [sample.merge(value: "app-renewed")] })
    response = broker.exchange("client" => "selftest-edge-profile", "cookies" => response["cookies"], "ack" => response["ack"])
    check.("sessão Edge: CDP exporta renovação feita no app", response["cookies"].first["value"] == "app-renewed")
    broker.exchange("client" => "selftest-edge-profile", "cookies" => [], "ack" => response["ack"])
    other_cookies = $cdp.call("Storage.getCookies").dig("result", "cookies")
    check.("sessão Edge: logout exclui cookie exato sem apagar outros sites", cookie_store.snapshot.empty? && other_cookies.any? { |c| c["name"] == "unrelated" && c["value"] == "keep" })
    n_launched = launched.size
    on_ui { tab1.left.execute_script("location.href = '/launcher-doc.exe'") }
    rv = wait_until(15) { tab1.right if tab1.right && DocReader.viewer_page?(tab1.right.source) }
    check.("leitor: documento abre no painel do app, sem executar o .exe", rv && launched.size == n_launched,
           on_ui { [tab1.right&.source, launched] })
    if rv
      body = nil
      20.times do
        body = eval_in.(rv, "(document.getElementById('title').innerText) + ' | ' + ((document.querySelector('#doc-wrap')||{}).innerText||'')").to_s
        break if body.include?("Procedimento")
        sleep 0.5
      end
      check.("leitor: Word (.docx.gz) exibido com as variáveis do .exp",
             body.include?("Procedimento de teste") && body.include?("Título vindo do SoftExpert") && body.include?("PRC-001"), body)
      bottom = eval_in.(rv, "JSON.stringify({ sheets: document.getElementById('sheets').offsetHeight, " \
                            "gap: innerHeight - document.getElementById('main').getBoundingClientRect().bottom })").to_s
      binfo = JSON.parse(bottom) rescue {}
      check.("leitor: no Word não sobra barra no rodapé (documento vai até o fim)",
             binfo["sheets"] == 0 && binfo["gap"].to_f.abs < 1, bottom)
      30.times do
        break if eval_in.(rv, "document.getElementById('doc-wrap')?.dataset.layoutReady === 'true'")
        sleep 0.1
      end
      word_bounds = JSON.parse(eval_in.(rv, <<~JS))
        (() => {
          const main = document.getElementById('main'), wrap = document.getElementById('doc-wrap');
          const page = wrap.querySelector('section.docx'), last = wrap.querySelector('table tr td:last-child');
          const negative = [...wrap.querySelectorAll('span')].find(el => el.textContent === 'MARGEM ESQUERDA LEGIVEL');
          const bounds = main.getBoundingClientRect(), style = getComputedStyle(page);
          return JSON.stringify({ overflow: style.overflow, margin: style.paddingLeft,
            fits: main.scrollWidth <= main.clientWidth + 2,
            left: negative.getBoundingClientRect().left >= bounds.left,
            right: last.getBoundingClientRect().right <= bounds.right,
            fit: document.getElementById('fit-width').getAttribute('aria-pressed') });
        })()
      JS
      check.("Word: margens preservadas e conteúdo largo/negativo acessível sem corte", word_bounds["overflow"] == "visible" && word_bounds["margin"] == "96px" && word_bounds["left"] && word_bounds["right"] && word_bounds["fits"] && word_bounds["fit"] == "true", word_bounds.inspect)
      on_ui { win.set_split_ratio(0.85, false) }
      sleep 0.3
      check.("Word: ajustar à largura acompanha painel estreito", eval_in.(rv, "document.getElementById('main').scrollWidth <= document.getElementById('main').clientWidth + 2"))
      eval_in.(rv, "document.dispatchEvent(new KeyboardEvent('keydown', {key:'0',ctrlKey:true})); document.getElementById('zoom-in').click()")
      check.("Word: zoom manual mantém rolagem para ler tabelas largas", eval_in.(rv, "document.getElementById('zoom-val').textContent === '110%' && document.getElementById('main').scrollWidth > document.getElementById('main').clientWidth && document.getElementById('fit-width').getAttribute('aria-pressed') === 'false'"))
      eval_in.(rv, "document.getElementById('fit-width').click()")
      on_ui { win.set_split_ratio(0.7, false) }
      check.("leitor: SoftExpert avisado (notifyURL e auditURL)",
             wait_until(5) { hits.().include?("/notify") && hit_log.include?("/audit") }, hits.().inspect)
      controls = JSON.parse(eval_in.(chrome, "JSON.stringify({ fixed: !!document.querySelector('#split-right-header select'), popup: document.getElementById('btn-promote-split').getAttribute('aria-haspopup'), download: !document.getElementById('btn-download-reader').classList.contains('hidden') })"))
      items = on_ui { win.reader_menu_items }
      check.("Fast: opções ocultas no cabeçalho e menu com download", !controls["fixed"] && controls["popup"] == "menu" && controls["download"] && items.map { |i| i[:label] } == ["Abrir no aplicativo original", "Abrir em nova guia", "Abrir em nova janela", "Baixar arquivo"], controls.inspect)
      on_ui { chrome.execute_script("document.getElementById('btn-promote-split').click()") }
      sleep 0.8
      Win32.call(:PostMessageW, win.hwnd, 0x001F, 0, 0)
      check.("Fast: clicar no ícone abre menu e cancelar mantém o documento", (on_ui(5) { tab1.right == rv && launched.size == n_launched } rescue false))
      check.("Fast: informações sem fundo e sem botão duplicado no painel",
             eval_in.(rv, "[...document.querySelectorAll('.badge')].every(el => getComputedStyle(el).backgroundColor === 'rgba(0, 0, 0, 0)') && document.getElementById('reader-actions').hidden"))
      saved_doc = File.join(tmp, "baixado.docx")
      save_dialog = Win32.method(:save_file_dialog)
      dialogs = []
      begin
        Win32.define_singleton_method(:save_file_dialog) { |*args| dialogs << args; saved_doc }
        eval_in.(chrome, "document.getElementById('btn-download-reader').click()")
        check.("Fast: download pelo botão do painel preserva o original", wait_until(5) { File.file?(saved_doc) } && File.binread(saved_doc) == DOCX && dialogs.size == 1)
        choose_open.(chrome, "btn-promote-split", 4)
        check.("Fast: menu Baixar arquivo abre o salvamento", dialogs.size == 2 && File.binread(saved_doc) == DOCX)
        session = on_ui { app.reader_sessions[rv.data[:reader_id]][:session] }
        session[:download_allowed] = false
        on_ui { app.reader_message({ "doc" => rv.data[:reader_id], "action" => "download" }, rv) }
        check.("Fast: salvar desativado impede download também no backend", dialogs.size == 2)
        blocked_ui = false
        20.times do
          blocked_ui = eval_in.(chrome, "!document.getElementById('btn-download-reader').classList.contains('hidden') && document.getElementById('btn-download-reader').disabled && document.getElementById('btn-download-reader').title.includes('SoftExpert') && document.getElementById('btn-download-reader').textContent.includes('Baixar')")
          break if blocked_ui
          sleep 0.1
        end
        check.("Fast: botão permanece visível e explica bloqueio de download", blocked_ui && on_ui { win.reader_menu_items.last[:disabled] })
        session[:download_allowed] = true
        Win32.define_singleton_method(:save_file_dialog) { |*| nil }
        on_ui { app.reader_message({ "doc" => rv.data[:reader_id], "action" => "download" }, rv) }
        check.("Fast: cancelar download preserva o documento", File.binread(saved_doc) == DOCX)
        Win32.define_singleton_method(:save_file_dialog) { |*| File.join(tmp, "pasta-inexistente", "arquivo.docx") }
        on_ui { app.reader_message({ "doc" => rv.data[:reader_id], "action" => "download" }, rv) }
        failure_shown = false
        20.times do
          failure_shown = eval_in.(rv, "!document.getElementById('download-status').hidden && document.getElementById('download-status').textContent.includes('Não foi possível salvar')")
          break if failure_shown
          sleep 0.1
        end
        check.("Fast: falha ao salvar mostra motivo e libera nova tentativa", failure_shown && on_ui { !app.reader_sessions[rv.data[:reader_id]][:downloading] })
      ensure
        Win32.define_singleton_method(:save_file_dialog, save_dialog)
      end
      choose_open.(chrome, "btn-promote-split", 1)
      check.("leitor: botão 'Abrir no aplicativo original' executa o lançador",
             wait_until(8) { launched.size == n_launched + 1 && File.read(launched.last) == "MZ-lancador-doc" }, launched.inspect)

      on_ui { tab1.left.execute_script("location.href = '/launcher-xlsx.exe'") }
      first_id = DocReader.doc_id_of(on_ui { rv.source })
      ok = wait_until(15) do
        src = tab1.right&.source.to_s
        DocReader.viewer_page?(src) && DocReader.doc_id_of(src) != first_id
      end
      check.("leitor: novo documento substitui o anterior (temporários limpos)",
             ok && wait_until(5) { hits.().include?("/cleaner") }, hits.().inspect)
      table = nil
      20.times do
        table = eval_in.(tab1.right, "JSON.stringify({ t: (document.querySelector('table.grid')||{}).innerText||'', " \
                                     "s: [...document.querySelectorAll('#sheets button')].map(b => b.textContent) })").to_s
        break if table.include?("Parafuso")
        sleep 0.5
      end
      tinfo = JSON.parse(table) rescue {}
      check.("leitor: Excel (.xlsx.gz) exibido como planilha, com abas",
             tinfo["t"].to_s.include?("Parafuso") && tinfo["t"].to_s.include?("1234,5") && tinfo["s"] == %w[Plan1 Resumo], table)
      download_from.(chrome, "btn-download-reader", XLSX, "planilha", ".xlsx")
      numbers = eval_in.(tab1.right, "[...document.querySelectorAll('table.grid tbody tr:nth-child(3) td:not(.rowh)')].map(c => [c.textContent, c.classList.contains('num')])")
      check.("Excel: formatos da célula preservam código numérico sem separadores artificiais",
             numbers == [["13000222", true], ["13.000.222", true], ["1234,50", true], ["00000222", true], ["12,50%", true], ["01/01/2025", true], ["0013000222", false]], numbers.inspect)
      formatted = eval_in.(tab1.right, <<~JS)
        (() => {
          const cell = document.querySelector('table.grid tbody tr:nth-child(4) td:nth-child(2)');
          const css = getComputedStyle(cell);
          return cell.rowSpan === 2 && cell.colSpan === 2 && css.whiteSpace === 'pre-wrap' &&
            css.textAlign === 'center' && css.color === 'rgb(0, 51, 153)' && css.backgroundColor === 'rgb(255, 255, 0)' &&
            getComputedStyle(document.querySelector('table.grid tbody tr:nth-child(6)')).display === 'none';
        })()
      JS
      check.("Excel: mesclagem, quebra de texto, cores e linhas ocultas preservadas", formatted)
      eval_in.(tab1.right, "document.querySelectorAll('#sheets button')[1].click()")
      sleep 0.5
      t2 = eval_in.(tab1.right, "(document.querySelector('table.grid')||{}).innerText||''").to_s
      check.("leitor: trocar de aba da planilha", t2.include?("Total geral"), t2)

      on_ui { win.close_split(tab1) }
      sha = Digest::SHA1.hexdigest(XLSX)
      check.("leitor: ao fechar, faz o checkin com tamanho e hash do arquivo",
             wait_until(5) { hits.().any? { |h| h.start_with?("/checkin?") && h.include?("nrsize=#{XLSX.bytesize}") && h.include?("nmfilehash=#{sha}") } },
             hit_log.grep(/checkin/).inspect)
      check.("leitor: checkin só uma vez (o 1º documento foi para o aplicativo original)",
             hit_log.count { |h| h.start_with?("/checkin") } == 1, hit_log.grep(/checkin/).inspect)

      # ---- modo Normal/Fast + protocolo sesuite-file-net: (SoftExpert chama direto depois do 1º uso)
      poll = ->(&b) { 20.times { return true if b.call; sleep 0.25 }; false }
      mode_text = -> { eval_in.(chrome, "document.getElementById('mode-btn').textContent").to_s }
      check.("botão de modo na 1ª linha mostra 'Fast' (negrito)",
             mode_text.() == "Fast" && eval_in.(chrome, "getComputedStyle(document.getElementById('mode-btn')).fontWeight").to_s == "700",
             mode_text.())
      proto = "sesuite-file-net:#{["#{BASE}/doc/leitor-doc"].pack('m0')}"
      on_ui { tab1.left.execute_script("location.href = #{proto.to_json}") }
      ok = wait_until(15) { tab1.right && DocReader.viewer_page?(tab1.right.source) }
      check.("modo Fast: sesuite-file-net: abre no leitor do app (não vai para o Word)",
             ok && !externals.include?(proto), on_ui { [tab1.right&.source, externals.last] })
      moving_view = on_ui { tab1.right }
      moving_id = on_ui { moving_view.data[:reader_id] }
      40.times do
        break if eval_in.(moving_view, "!!document.querySelector('#doc-wrap') && typeof document.getElementById('zoom-in').onclick === 'function'")
        sleep 0.1
      end
      eval_in.(moving_view, "document.dispatchEvent(new KeyboardEvent('keydown', {key:'0',ctrlKey:true})); document.getElementById('zoom-in').click()")
      choose_open.(chrome, "btn-promote-split", 2)
      moving_tab = wait_until(5) { win.tabs.find { |t| t.left == moving_view } }
      check.("Fast: abrir em guia move o leitor sem recarregar", moving_tab && on_ui { tab1.right.nil? && app.reader_sessions.key?(moving_id) })
      standalone_ready = false
      20.times do
        standalone_ready = eval_in.(moving_view, "document.getElementById('zoom-val').textContent === '110%' && !document.getElementById('reader-actions').hidden && !document.querySelector('#reader-actions select') && document.getElementById('open-original').getAttribute('aria-haspopup') === 'menu'")
        break if standalone_ready
        sleep 0.1
      end
      check.("Fast: guia preserva zoom e mostra ações próprias", standalone_ready,
             eval_in.(moving_view, "JSON.stringify({zoom: document.getElementById('zoom-val').textContent, hidden: document.getElementById('reader-actions').hidden, menu: document.getElementById('open-original').getAttribute('aria-haspopup')})"))
      download_from.(moving_view, "download", DOCX, "guia", ".docx")
      choose_open.(moving_view, "open-original", 3)
      reader_window = wait_until(8) { app.windows.find { |w| w != win && w.tabs.include?(moving_tab) } }
      check.("Fast: abrir em nova janela mantém a mesma view e sessão", reader_window && on_ui { moving_view.data[:win] == reader_window && app.reader_sessions.key?(moving_id) })
      if reader_window
        download_from.(moving_view, "download", DOCX, "janela", ".docx")
        choose_open.(moving_view, "open-original", 3)
        next_reader_window = wait_until(8) { app.windows.find { |w| w != win && w != reader_window && w.tabs.include?(moving_tab) } }
        check.("Fast: mover única guia para nova janela aguarda a transferência", next_reader_window && on_ui { !app.windows.include?(reader_window) && !moving_view.closed? })
        reader_window = next_reader_window if next_reader_window
        options = on_ui { reader_window.reader_menu_items[2][:items] }
        check.("Fast: submenu oferece janela já aberta", options.any? { |i| i[:window] == win.hwnd.to_s }, options.inspect)
        choose_open.(moving_view, "open-original", 4)
        check.("Fast: enviar para janela existente preserva sessão e fecha janela vazia", wait_until(8) { win.tabs.include?(moving_tab) && !app.windows.include?(reader_window) && app.reader_sessions.key?(moving_id) })
      end
      on_ui { win.close_tab(moving_tab.id); win.switch_tab(tab1.id) }
      check.("Fast: fechar leitor movido libera a sessão", wait_until(5) { !app.reader_sessions.key?(moving_id) })

      eval_in.(chrome, "document.getElementById('mode-btn').click()")
      check.("clicar no botão troca para 'Normal' e salva a preferência",
             wait_until(5) { !app.reader_on } && poll.() { mode_text.() == "Normal" } && Settings.pref("modo") == "Normal",
             [app.reader_on, mode_text.(), Settings.pref("modo")].inspect)
      on_ui { tab1.left.execute_script("location.href = #{proto.to_json}") }
      check.("modo Normal: sesuite-file-net: vai para o aplicativo padrão",
             wait_until(5) { externals.include?(proto) } && on_ui { tab1.right.nil? }, externals.last)
      eval_in.(chrome, "document.getElementById('mode-btn').click()")
check.("clicar de novo volta para 'Fast'", wait_until(5) { app.reader_on } && poll.() { mode_text.() == "Fast" }, mode_text.())

# ---- .docx enquanto o Word liga: aguarda sem mostrar paginação provisória incorreta
begin
  on_ui { win.close_split(tab1) }
  stubbed_target = OfficeConvert.method(:target_ext)
  real_convert = OfficeConvert.method(:convert)
  real_available = OfficeConvert.method(:available?)
  OfficeConvert.define_singleton_method(:target_ext) { |ext| ext == ".docx" ? ".pdf" : stubbed_target.call(ext) }
  OfficeConvert.define_singleton_method(:available?) { |_| true }
  release = false
  OfficeConvert.define_singleton_method(:convert) do |source, **|
    150.times { release ? break : sleep(0.1) }
    source.sub(/\.docx\z/, "-convertido.pdf").tap { |path| File.binwrite(path, "%PDF-1.4\n%%EOF") }
  end
  preview_url = "sesuite-file-net:#{["#{BASE}/doc/leitor-doc"].pack('m0')}"
  on_ui { tab1.left.execute_script("location.href = #{preview_url.to_json}") }
  preview_view = wait_until(10) { tab1.right if tab1.right && DocReader.viewer_page?(tab1.right.source) }
  preview_state = -> { eval_in.(preview_view, "JSON.stringify([document.getElementById('kind').textContent, !!document.querySelector('section.docx'), !!document.querySelector('iframe.pdf')])").to_s }
  shown = false
  60.times do
    shown = preview_state.() == '["DOCX",false,false]' && eval_in.(preview_view, "document.getElementById('status')?.textContent.includes('Aguarde')")
    break if shown
    sleep 0.1
  end
  check.("DOCX: aguarda o Word sem mostrar margens provisórias incorretas", shown, preview_state.())
  eval_in.(preview_view, "window.loadingProbe = { element: document.querySelector('#status .spinner'), transform: getComputedStyle(document.querySelector('#status .spinner')).transform }")
  sleep 0.55 # atravessa várias consultas de info.json e parte de uma volta da animação
  rotating = eval_in.(preview_view, "window.loadingProbe.element === document.querySelector('#status .spinner') && window.loadingProbe.transform !== getComputedStyle(window.loadingProbe.element).transform")
  check.("loading: gira continuamente entre consultas sem recriar o indicador", rotating)
  release = true
  swapped = false
  60.times { break if (swapped = preview_state.() == '["DOCX",false,true]'); sleep 0.1 }
  check.("DOCX: exibe diretamente o PDF paginado pelo Word", swapped, preview_state.())
ensure
  release = true
  OfficeConvert.define_singleton_method(:target_ext, stubbed_target)
  OfficeConvert.define_singleton_method(:convert, real_convert)
  OfficeConvert.define_singleton_method(:available?, real_available)
  on_ui { win.close_split(tab1) }
end

# ---- formatos antigos (.doc/.xls) convertidos pelo Word/Excel da máquina (só se instalados)
if OfficeConvert.available?("Word") && OfficeConvert.available?("Excel")
  { "docantigo" => ["DOC", "iframe.pdf"], "xlsantigo" => ["XLS", "table.grid"] }.each do |name, (label, sel)|
    on_ui { win.close_split(tab1) }
    p2 = "sesuite-file-net:#{["#{BASE}/doc/leitor-#{name}"].pack('m0')}"
    on_ui { tab1.left.execute_script("location.href = #{p2.to_json}") }
    v = wait_until(15) { tab1.right if tab1.right && DocReader.viewer_page?(tab1.right.source) }
    state = nil
    120.times do # Word/Excel frio pode levar ~10 s
      state = v && eval_in.(v, "JSON.stringify({ kind: document.getElementById('kind').textContent, " \
                               "ok: !!document.querySelector(#{sel.to_json}), " \
                               "txt: (document.querySelector('table.grid')||{}).innerText||'', " \
                               "st: (document.querySelector('#status .big')||{}).innerText||'' })").to_s
      break if state.to_s.include?('"ok":true')
      sleep 0.5
    end
    info = JSON.parse(state.to_s) rescue {}
    extra = label == "XLS" ? info["txt"].to_s.include?("Parafuso") : true
    check.(label == "DOC" ? "DOC convertido para PDF e exibido no FAST" : "XLS convertido pelo Excel e exibido",
           info["ok"] && info["kind"] == label && extra, state)
    entry = on_ui { app.reader_sessions[v.data[:reader_id]] }
    if label == "DOC"
      item = DocReader.selected_file(entry[:session])
      check.("DOC: prévia PDF separada do original", item[:ext] == ".doc" && item[:render_ext] == ".pdf" && item[:file] != item[:render_file])
      check.("DOC: visualização não abre Word externamente", word_launched.empty?)
      entry[:session][:download_allowed] = false
      pdf = File.join(tmp, "word-exportado.pdf")
      saved_dialog = Win32.method(:save_file_dialog)
      begin
        Win32.define_singleton_method(:save_file_dialog) { |*| pdf }
        on_ui { app.reader_context(v); win.sync_chrome }
        ready_export = wait_until(5) { app.reader_export_state(entry) }
        eval_in.(chrome, "document.getElementById('btn-export-reader').click()")
        check.("Word: exportar PDF funciona com original bloqueado para download", ready_export && wait_until(OfficeConvert::TIMEOUT + 5) { File.file?(pdf) } && File.binread(pdf).start_with?("%PDF") && !app.reader_download_state(entry)[:allowed])
      ensure
        Win32.define_singleton_method(:save_file_dialog, saved_dialog)
        entry[:session][:download_allowed] = true
        on_ui { app.reader_context(v); win.sync_chrome }
      end
    else
      check.("Excel: exportação para PDF não aparece", !app.reader_export_state(entry) && eval_in.(chrome, "document.getElementById('btn-export-reader').classList.contains('hidden')"))
    end
    original_ext = label.downcase
    download_from.(chrome, "btn-download-reader", File.binread(File.join(ROOT, "tools/fixtures/teste.#{original_ext}")), "convertido-#{original_ext}", ".#{original_ext}")
  end
  on_ui { win.close_split(tab1) }
else
  puts "(Word/Excel não instalados: cenários de .doc/.xls pulados)"
end
    end

    ["protocolo", "download"].each do |source|
      on_ui { win.close_split(tab1) }
      url = source == "download" ? '/package.zip' : "sesuite-file-net:#{["#{BASE}/doc/leitor-pacote"].pack('m0')}"
      on_ui { tab1.left.execute_script("location.href = #{url.to_json}") }
      wait_message = false
      20.times do
        wait_message = eval_in.(chrome, "!document.getElementById('reader-wait').classList.contains('hidden') && document.getElementById('reader-wait').textContent.includes('Aguarde.....')")
        break if wait_message
        sleep 0.05
      end
      check.("ZIP via #{source}: Aguarde aparece durante download e preparo", wait_message)
      package_view = wait_until(10) { tab1.right if tab1.right && DocReader.viewer_page?(tab1.right.source) }
      has_list = false
      30.times do
        has_list = package_view && eval_in.(package_view, "document.querySelectorAll('#files option').length === 2 && !document.getElementById('file-bar').hidden")
        break if has_list
        sleep 0.1
      end
      check.("ZIP via #{source}: lista todos os arquivos", has_list)
      finished = wait_until(5) { !app.reader_waiting?(win) }
      check.("ZIP via #{source}: Aguarde desaparece ao exibir o documento", finished && eval_in.(chrome, "document.getElementById('reader-wait').classList.contains('hidden')"))
      if package_view && has_list
        eval_in.(package_view, "document.getElementById('files').value = '1'; document.getElementById('files').dispatchEvent(new Event('change'))")
        loaded = false
        40.times do
          loaded = eval_in.(package_view, "!!document.querySelector('table.grid') && document.getElementById('title').textContent === 'planilha.xlsx'")
          break if loaded
          sleep 0.1
        end
        check.("ZIP via #{source}: seleção abre outro arquivo", loaded)
        download_from.(chrome, "btn-download-reader", XLSX, "pacote-#{source}", ".xlsx")
        if source == "download"
          choose_open.(chrome, "btn-promote-split", 1)
          check.("ZIP baixado: aplicativo original recebe o arquivo selecionado", File.extname(launched.last) == ".xlsx" && File.binread(launched.last) == XLSX)
        end
      end
    end
    on_ui { win.close_split(tab1) }

    waiting_entries = on_ui { [{ wait_token: app.reader_wait_start(win) }, { wait_token: app.reader_wait_start(win) }] }
    on_ui { app.reader_wait_finish(waiting_entries.first) }
    on_ui { true }
    check.("Aguarde permanece enquanto houver outra abertura em andamento", on_ui { app.reader_waiting?(win) })
    on_ui { app.reader_wait_finish(waiting_entries.last) }
    check.("Aguarde encerra após a última abertura", wait_until(5) { !app.reader_waiting?(win) })
    failed_open = Queue.new
    on_ui { app.start_reader(win, tab1.left, "#{BASE}/missing-reader.jnlp", original: -> { failed_open << true }) }
    check.("falha de preparo não deixa Aguarde preso na tela", failed_open.pop(timeout: 5) && wait_until(5) { !app.reader_waiting?(win) })

    on_ui { win.set_split_ratio(0.5, false) } # sem split: não deve quebrar
    on_ui { win.open_url_in_split(tab1, "#{BASE}/capture/doc.html") }
    check.("abrir URL no split programaticamente", wait_until(8) { tab1.right&.source.to_s.include?("/capture/") })
    on_ui { win.switch_tab(tab1.id) } # a divisória só existe na aba ativa
    on_ui { win.set_split_ratio(0.4, true) }
    check.("tamanho do split memorizado", (Settings.split_ratio_for("#{BASE}/capture/doc.html") - 0.4).abs < 0.001)

    # Três views simultâneas; navegação específica do principal é encaminhada ao secundário.
    Settings.save_pref("secondary_paths", ["/second"])
    on_ui { tab1.left.execute_script("window.open('#{BASE}/second', '_blank')") }
    secondary = wait_until(10) { tab1.secondary if tab1.secondary&.source.to_s.end_with?("/second") }
    check.("split secundário abre terceiro painel mantendo origem e principal", secondary && on_ui { tab1.left && tab1.right && tab1.secondary })
    geometry = eval_in.(chrome, "JSON.stringify({ right: document.getElementById('split-right-header').getBoundingClientRect().toJSON(), secondary: document.getElementById('secondary-header').getBoundingClientRect().toJSON(), star: !!document.getElementById('btn-split-favorites') })")
    geometry = JSON.parse(geometry)
    check.("terceiro painel é menor, sem sobreposição, com favorito ao lado do +", geometry["star"] && geometry["secondary"]["width"] < geometry["right"]["width"] && geometry["secondary"]["left"] >= geometry["right"]["right"])
    on_ui { win.set_split_ratio(0.5, false) }
    original_right = on_ui { tab1.right }
    on_ui { win.close_split(tab1, target: :secondary) }
    check.("fechar secundário preserva split principal", on_ui { tab1.secondary.nil? && tab1.right == original_right && !original_right.closed? })
    Settings.save_pref("secondary_paths", [])

    if tab2
      on_ui { win.handle_tab_drag_end("id" => tab2.id, "outside" => true) }
      w2 = wait_until(10) { app.windows.find { |w| w != win && w.tabs.include?(tab2) } }
      check.("arrastar aba para fora -> nova janela (sem recarregar)", !w2.nil?, on_ui { app.windows.size })
      check.("aba movida continua na mesma página", w2 && on_ui { tab2.left.source.include?("/other.html") && tab2.title == "opener-ok" })
      if w2
        # modo Normal/Fast é por janela: trocar na janela nova não mexe na original
        before = on_ui { [win.reader_on, w2.reader_on] }
        on_ui { w2.run_command(:toggle_reader) }
        after = on_ui { [win.reader_on, w2.reader_on] }
        check.("modo Normal/Fast é por janela (trocar numa não muda a outra)",
               before[0] == before[1] && after[0] == before[0] && after[1] == !before[1], [before, after].inspect)
        proto2 = "sesuite-file-net:#{["#{BASE}/doc/leitor-doc"].pack('m0')}"
        sent = externals.count(proto2)
        on_ui { tab2.left.execute_script("location.href = #{proto2.to_json}") }
        check.("janela em Normal manda sesuite-file-net: ao aplicativo padrão (a outra segue em Fast)",
               !after[1] && after[0] && wait_until(5) { externals.count(proto2) > sent }, [after, externals.last].inspect)
      end
    end

# ---- logger cai no meio da sessão: páginas novas não podem ficar pausadas ("Depurador pausado")
$cdp.simulate_failure!
sleep 2.5
on_ui { win.new_tab("#{BASE}/second?depois-da-queda") }
t4 = wait_until(15) { win.tabs.find { |t| t.left&.source.to_s.include?("depois-da-queda") } }
check.("logger caiu e reconectou: página nova abre normalmente (não fica pausada)",
       t4 && wait_until(8) { t4.title == "Segunda" }, on_ui { t4&.title })
sleep 1

    # O navegador realmente termina na bandeja; cookies de sessão ficam apenas na RAM.
    $cdp.call("Storage.setCookies", { cookies: [{ name: "tray-session", value: "initial", url: BASE, httpOnly: true }] })
    app.keep_in_background = -> { true }
    app.before_last_close = -> { $cdp.snapshot_cookies }
    app.on_background = -> { $cdp.pause }
    app.on_restore = -> { $cdp.resume }
    on_ui { app.windows.dup.each(&:close_window) }
    check.("bandeja: fecha o navegador e mantém os cookies em memória", app.background? && $cdp.read_cookies.any? { |c| c["name"] == "tray-session" && c["value"] == "initial" })
    $cdp.set_cookie_params([{ name: "tray-session", value: "renewed-offline", url: BASE, path: "/", httpOnly: true }])
    sleep 2
    on_ui { app.restore }
    restored_win = wait_until(20) { w = app.windows.first; w if w&.tabs&.first&.left && !w.tabs.first.left.data[:loading] }
    restored = $cdp.call("Storage.getCookies")&.dig("result", "cookies")&.find { |c| c["name"] == "tray-session" }
    check.("bandeja: restaura a sessão renovada antes de carregar a GUI", restored_win && restored && restored["value"] == "renewed-offline" && restored["session"] && restored["httpOnly"], restored && restored.slice("session", "httpOnly"))
    on_ui { app.windows.dup.each(&:close_window); app.restore }
    immediate = wait_until(20) { w = app.windows.first; w if w&.tabs&.first&.left && !w.tabs.first.left.data[:loading] }
    restored = $cdp.call("Storage.getCookies")&.dig("result", "cookies")&.find { |c| c["name"] == "tray-session" }
    check.("bandeja: fechar e reabrir imediatamente também preserva a sessão", immediate && restored && restored["value"] == "renewed-offline")
    app.keep_in_background = -> { false }
  rescue Exception => e
    check.("execução do teste", false, "#{e.class}: #{e.message} @ #{e.backtrace&.first}")
  ensure
    sleep 0.5
    on_ui { app.windows.dup.each(&:close_window) } rescue nil
    word_launched.each do |path|
      File.chmod(0o644, path) if File.file?(path)
      parent = File.expand_path(File.dirname(path))
      temp_prefix = File.expand_path(Dir.tmpdir).tr("\\", "/").downcase + "/"
      FileUtils.rm_rf(parent) if parent.tr("\\", "/").downcase.start_with?(temp_prefix) && File.basename(parent).start_with?("sesuite-word-")
    end
    sleep 2
    UI.post { UI.quit }
  end
end

# Igual ao app.rb: logger DevTools conectado antes da primeira janela (pausa cada alvo novo
# até o logger liberar — o teste confirma que isso não trava popups).
cdp = CdpLogger.new(port: port, log: log, hook_js: File.read(File.join(ROOT, "lib/hook.js"), encoding: "UTF-8"),
                    on_ready: -> { Thread.new { cdp.restore_cookies; UI.post { app.mark_ready } } })
$cdp = cdp
app.start(File.join(ROOT, "vendor", "WebView2Loader.dll"), File.join(tmp, "data")) do
  cdp.start
  app.new_window(url: SuiteSite.homepage)
end
UI.run
runner.join(5)
cdp.stop
log.close

text = File.read(log.text_path, encoding: "UTF-8")
check.("log: navegação da aba inicial registrada", text.match?(%r{\[NAV\s*\].*/home}))
check.("log: window.open do popup registrado (POPUP)", text.include?("[POPUP   ]") && text.include?("/capture/doc.html"))
check.("log: clique/JS do hook.js chega no log (JS-OPEN)", text.include?("[JS-OPEN ]"))
check.("log: urigeneric registrado como PROTO", text.match?(/\[PROTO\s*\].*urigeneric:teste123/))
check.("log: navegação DENTRO do popup registrada", text.match?(%r{\[NAV\s*\].*/other\.html}))
check.("log: requisições do popup registradas", text.match?(%r{\[REQ\s*\].*GET Document .*/other\.html}))
check.("log: permissão registrada (PERM)", text.match?(/\[PERM\s*\].*localizacao bloqueada \(decisão salva\)/))
check.("rastreio: link .jnlp decodificado do nome do .exe", text.include?("link .jnlp decodificado: #{BASE}/doc/teste.jnlp"))
check.("rastreio: argumentos do .jnlp decodificados, token mascarado",
       text.include?("main-class: br.SeViewer") && text.include?('-paramExe="visualizador.exe" "doc.pdf"') &&
       text.include?("token=abcdef…(16)") && !text.include?("abcdef1234567890"),
       text.lines.grep(/EXE-JNLP/).join)
check.("log: logger reconectou e voltou a registrar depois da queda",
       text.include?("reconectando") && text.scan("conectado ao DevTools").size >= 2 && text.match?(%r{[NAV *].*depois-da-queda}),
       text.lines.grep(/CDP  |depois-da-queda/).first(6).join)
check.("log: sem erros internos", !text.match?(/ERRO|CDP-ERR/), text.lines.grep(/ERRO|CDP-ERR/).first(3).join)

passed = results.count { |_, ok| ok }
puts "\n#{passed}/#{results.size} cenários passaram  (logs em #{tmp})"
exit(passed == results.size ? 0 : 1)
