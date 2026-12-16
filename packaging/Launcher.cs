using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

[assembly: AssemblyTitle("SE Suite WebViewer")]
[assembly: AssemblyProduct("SE Suite WebViewer")]
[assembly: AssemblyDescription("SE Suite WebViewer")]
[assembly: AssemblyCompany("SE Suite WebViewer")]
[assembly: AssemblyVersion("1.0.0.0")]
internal static class Launcher {
    // CommandLineToArgvW-compatible quoting, including trailing backslashes.
    static string Quote(string value) {
        var result = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in value) {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') result.Append('\\', slashes * 2 + 1).Append(c);
            else result.Append('\\', slashes).Append(c);
            slashes = 0;
        }
        return result.Append('\\', slashes * 2).Append('"').ToString();
    }
    [STAThread]
    static int Main(string[] args) {
        try {
            string root = Directory.GetParent(AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\')).FullName;
            string version = File.ReadAllText(Path.Combine(root, "current.txt")).Trim();
            if (!Regex.IsMatch(version, @"\A\d+\.\d+\.\d+\z")) throw new Exception("Versão instalada inválida.");
            string folder = Path.Combine(root, "versions", version);
            bool update = args.Length == 1 && args[0] == "--update";
            bool uninstall = args.Length == 1 && args[0] == "--uninstall";
            var info = new ProcessStartInfo();
            if (update || uninstall) {
                info.FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
                info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File " + Quote(Path.Combine(folder, "packaging", update ? "Update.ps1" : "Uninstall.ps1")) + " -InstallRoot " + Quote(root) + " -Interactive";
                if (update) info.Arguments += " -Install";
                info.CreateNoWindow = true;
                info.WindowStyle = ProcessWindowStyle.Hidden;
            } else {
                info.FileName = Path.Combine(folder, "SE Suite WebViewer.exe");
                info.Arguments = string.Join(" ", Array.ConvertAll(args, Quote));
            }
            info.WorkingDirectory = root;
            info.UseShellExecute = false;
            Process.Start(info);
            return 0;
        } catch (Exception error) {
            MessageBox.Show(error.Message, "SE Suite WebViewer", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
