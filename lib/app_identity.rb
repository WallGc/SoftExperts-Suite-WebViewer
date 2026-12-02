require "fiddle"

# Identidade do aplicativo para o Windows (AppUserModelID).
#
# O atalho do menu Iniciar aponta para o launcher (bin\sesuite-webviewer.exe), mas a janela
# pertence a outro processo (o executável Ruby empacotado). Sem uma identidade comum, o
# Windows trata os dois como programas diferentes: o ícone fixado na barra de tarefas não
# se agrupa com a janela aberta e "Fixar na barra de tarefas" fixaria o executável interno,
# que muda a cada versão. O instalador grava o mesmo ID no atalho; aqui o processo o adota.
module AppIdentity
  ID = "SESuiteWebViewer.App"

  def self.apply(id = ID)
    shell32 = Fiddle.dlopen("shell32.dll")
    set_id = Fiddle::Function.new(shell32["SetCurrentProcessExplicitAppUserModelID"],
      [Fiddle::TYPE_VOIDP], Fiddle::TYPE_LONG)
    set_id.call(Fiddle::Pointer[(id + "\0").encode("UTF-16LE")]).zero?
  rescue StandardError, Fiddle::DLError
    false
  end
end
