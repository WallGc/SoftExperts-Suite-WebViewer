using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

// Stable STDIO entry point installed once in each AI app. All tool code lives in
// the versioned host selected by the WebViewer's atomic runtime.json pointer.
internal static class MCPLauncher {
    static string Quote(string value) {
        var result = new StringBuilder("\""); int slashes = 0;
        foreach (char c in value) {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') result.Append('\\', slashes * 2 + 1).Append(c);
            else result.Append('\\', slashes).Append(c);
            slashes = 0;
        }
        return result.Append('\\', slashes * 2).Append('"').ToString();
    }
    static Thread Pump(Stream input, Stream output, bool closeOutput) {
        var thread = new Thread(delegate() {
            try {
                byte[] buffer = new byte[8192]; int count;
                while ((count = input.Read(buffer, 0, buffer.Length)) != 0) {
                    output.Write(buffer, 0, count);
                    output.Flush(); // MCP is interactive: flush each message before waiting for more input.
                }
            }
            catch (IOException) { }
            catch (ObjectDisposedException) { }
            finally { if (closeOutput) { try { output.Close(); } catch (IOException) { } } }
        });
        thread.IsBackground = true; thread.Start(); return thread;
    }
    static int Main(string[] args) {
        try {
            if (args.Length != 4 || args[0] != "--runtime" || args[2] != "--credential") throw new Exception();
            string pointer = Path.GetFullPath(args[1]);
            string root = Path.GetDirectoryName(pointer);
            string credential = Path.GetFullPath(args[3]);
            if (!string.Equals(Path.GetDirectoryName(credential), root, StringComparison.OrdinalIgnoreCase) || !File.Exists(credential)) throw new Exception();
            if (new FileInfo(pointer).Length > 16384) throw new Exception();
            var data = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(File.ReadAllText(pointer, Encoding.UTF8));
            if (Convert.ToInt32(data["format"]) != 1) throw new Exception();
            string host = Path.GetFullPath((string)data["host"]);
            if (!string.Equals(Path.GetDirectoryName(host), root, StringComparison.OrdinalIgnoreCase) ||
                !Regex.IsMatch(Path.GetFileName(host), @"\ASESuiteMCP-[a-f0-9]{16}\.exe\z")) throw new Exception();
            string expected = (string)data["sha256"];
            string actual;
            using (var file = File.OpenRead(host)) using (var hash = SHA256.Create()) {
                actual = BitConverter.ToString(hash.ComputeHash(file)).Replace("-", "").ToLowerInvariant();
            }
            if (!string.Equals(actual, expected, StringComparison.Ordinal)) throw new Exception();
            var info = new ProcessStartInfo(host, "--credential " + Quote(credential));
            info.UseShellExecute = false; info.CreateNoWindow = true;
            info.RedirectStandardInput = true; info.RedirectStandardOutput = true; info.RedirectStandardError = true;
            info.WorkingDirectory = root;
            info.EnvironmentVariables["SESUITE_MCP_MANAGED_RUNTIME"] = "1";
            using (var child = Process.Start(info)) {
                Pump(Console.OpenStandardInput(), child.StandardInput.BaseStream, true);
                var output = Pump(child.StandardOutput.BaseStream, Console.OpenStandardOutput(), false);
                var error = Pump(child.StandardError.BaseStream, Console.OpenStandardError(), false);
                child.WaitForExit(); output.Join(); error.Join(); return child.ExitCode;
            }
        } catch {
            Console.Error.WriteLine("Abra a versao atualizada do WebViewer e confira Configuracoes > Integracoes com IA. Reinicie a conexao no aplicativo de IA.");
            return 1;
        }
    }
}
