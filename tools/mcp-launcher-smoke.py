"""Verify the same installed Claude/ChatGPT entry point selects updated connector code."""
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import tempfile


def run(command, **kwargs):
    result = subprocess.run(command, capture_output=True, timeout=40,
                            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), **kwargs)
    assert result.returncode == 0, result.stderr.decode("utf8", errors="replace")
    return result


def main():
    launcher = pathlib.Path(sys.argv[1]).resolve()
    compiler = pathlib.Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    with tempfile.TemporaryDirectory(prefix="sesuite-mcp-update-") as temporary:
        root = pathlib.Path(temporary)
        credential = root / "client.json"
        credential.write_text("{}", encoding="utf8")
        pointer = root / "runtime.json"
        # This command is intentionally identical across the two simulated releases.
        command = [str(launcher), "--runtime", str(pointer), "--credential", str(credential)]
        source = root / "host.cs"
        bundle_launcher = root / "installed-Claude-extension.exe"
        bundle_launcher.write_bytes(launcher.read_bytes())
        results = []
        for marker in ("release-one", "release-two"):
            host = root / ("SESuiteMCP-" + hashlib.sha256(marker.encode()).hexdigest()[:16] + ".exe")
            source.write_text('using System; class Host { static int Main(string[] args) {'
                              'if (args.Length != 2 || args[0] != "--credential") return 2;'
                              'string line; while ((line = Console.ReadLine()) != null) '
                              '{ Console.WriteLine("' + marker + ':" + line); } return 0; } }', encoding="utf8")
            run([str(compiler), "/nologo", "/target:exe", "/out:" + str(host), str(source)])
            pointer.write_text(json.dumps({"format": 1, "host": str(host), "sha256": hashlib.sha256(host.read_bytes()).hexdigest()}), encoding="utf8")
            result = run(command, input=b'{"jsonrpc":"2.0","method":"ping"}\n')
            assert result.stdout == (marker + ':{"jsonrpc":"2.0","method":"ping"}\r\n').encode(), result.stdout
            # Claude keeps the originally installed extension file; it still loads release two.
            claude = [str(bundle_launcher)] + command[1:]
            assert run(claude, input=b"probe\n").stdout == (marker + ":probe\r\n").encode()
            results.append(result.stdout)
        assert results[0] != results[1]
        data = json.loads(pointer.read_text())
        data["sha256"] = "0" * 64
        pointer.write_text(json.dumps(data), encoding="utf8")
        blocked = subprocess.run(command, input=b"probe\n", capture_output=True, timeout=20,
                                 creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        assert blocked.returncode != 0 and not blocked.stdout
    print("PASSOU: iniciador fixo carrega duas releases sem reinstalar clientes; integridade e STDIO conferidos.")


if __name__ == "__main__":
    main()
