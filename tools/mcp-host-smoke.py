"""Exercise the packaged STDIO host without launching an AI app or touching user config."""
import json
import hashlib
import pathlib
import queue
import secrets
import socket
import subprocess
import sys
import tempfile
import threading


def main():
    host = pathlib.Path(sys.argv[1]).resolve()
    token = secrets.token_hex(32)
    client = sys.argv[3] if len(sys.argv) > 3 else "chatgpt"
    server = socket.socket()
    server.bind(("127.0.0.1", 0))
    server.listen(1)
    server.settimeout(40)
    calls = []
    errors = []

    def serve():
        try:
            connection, _ = server.accept()
            with connection, connection.makefile("rwb") as stream:
                for line in stream:
                    request = json.loads(line)
                    assert request["token"] == token
                    assert request["client"] == client
                    calls.append(request["action"])
                    result = {"ok": True} if request["action"] == "hello" else {
                        "ok": False,
                        "session": {"state": "expired", "login_required": True},
                        "error": {"code": "SESSION_EXPIRED", "message": "Entre novamente no WebViewer."},
                    }
                    stream.write((json.dumps(result) + "\n").encode("utf8"))
                    stream.flush()
        except Exception as error:
            errors.append(error)

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    try:
        with tempfile.TemporaryDirectory(prefix="sesuite mcp smoke ") as temporary:
            root = pathlib.Path(temporary)
            service = root / "service.json"
            service.write_text(json.dumps({"version": 1, "port": server.getsockname()[1], "instance": "smoke"}), encoding="utf8")
            credential = root / "credential.json"
            credential.write_text(json.dumps({"client": client, "token": token, "service": str(service)}), encoding="utf8")
            if len(sys.argv) > 2:
                backend = pathlib.Path(sys.argv[2]).resolve()
                digest = hashlib.sha256(backend.read_bytes()).hexdigest()
                current = root / ("SESuiteMCP-" + digest[:16] + ".exe")
                current.write_bytes(backend.read_bytes())
                runtime = root / "runtime.json"
                runtime.write_text(json.dumps({"format": 1, "host": str(current), "sha256": digest}), encoding="utf8")
                command = [str(host), "--runtime", str(runtime), "--credential", str(credential)]
            else:
                command = [str(host), "--credential", str(credential)]
            messages = [
                {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
                {"method": "notifications/initialized"},
                {"id": 2, "method": "tools/list"},
                {"id": 3, "method": "tools/call", "params": {"name": "verificar_sessao", "arguments": {}}},
                {"id": 4, "method": "tools/call", "params": {"name": "pesquisar_documentos", "arguments": {"titulo": "Teste"}}},
            ]
            process = subprocess.Popen(command, cwd=root, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
            replies = queue.Queue()
            def read_replies():
                for line in process.stdout:
                    replies.put(line)
                replies.put(None)
            reader = threading.Thread(target=read_replies, daemon=True)
            reader.start()
            output = []
            try:
                # Keep stdin open and wait after each request, just as Claude/ChatGPT do.
                # A batch sent with communicate() hid the launcher's buffering deadlock.
                for message in messages:
                    process.stdin.write((json.dumps({"jsonrpc": "2.0", **message}) + "\n").encode("utf8"))
                    process.stdin.flush()
                    if "id" in message:
                        try:
                            response = replies.get(timeout=15)
                        except queue.Empty:
                            raise AssertionError("MCP did not reply while stdin stayed open: " + message["method"])
                        assert response, "MCP host exited before replying."
                        output.append(json.loads(response.decode("utf8")))
                process.stdin.close()
                assert process.wait(timeout=20) == 0, process.stderr.read().decode("utf8", errors="replace")
                reader.join(5)
                assert replies.get(timeout=5) is None, "Unexpected STDIO output."
            finally:
                if process.poll() is None:
                    if sys.platform == "win32":
                        subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"], capture_output=True,
                                       creationflags=subprocess.CREATE_NO_WINDOW, timeout=10)
                    else:
                        process.kill()
                    process.stdin.close()
                    process.wait(timeout=10)
            assert len(output) == 4
            assert output[0]["result"]["serverInfo"]["name"] == "sesuite-webviewer"
            names = {tool["name"] for tool in output[1]["result"]["tools"]}
            assert {"verificar_sessao", "pesquisar_documentos", "pesquisar_workflows", "pesquisar_usuarios", "listar_modelos_workflow", "ler_formulario_workflow", "ler_anexo_workflow", "listar_arquivos", "ler_arquivo", "baixar_arquivo"} == names
            for response in output[2:]:
                assert response["result"]["isError"]
                assert response["result"]["structuredContent"]["session"]["login_required"]
                assert "SESSION_EXPIRED" in response["result"]["content"][0]["text"]
                assert token not in json.dumps(response)
            thread.join(5)
            assert not thread.is_alive()
            assert not errors, errors
            assert calls == ["hello", "verificar_sessao", "pesquisar_documentos"], calls
            print("PASSOU: MCP interativo com stdin aberto, dez ferramentas, sessao expirada e STDIO sem saida extra.")
    finally:
        server.close()


if __name__ == "__main__":
    main()
