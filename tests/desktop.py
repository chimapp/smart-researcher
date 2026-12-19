"""Call tools through the installed ChatGPT desktop app's bundled Codex runtime.
No model turn, credentials, production config or desktop chat history required.
"""
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import os
import re
import selectors
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
CLI = Path('/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex')
SERVER = "smart_researcher_probe"


class Runtime:
    def __init__(self, folder):
        env = {"PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":str(folder),
               "CODEX_HOME":str(folder), "TMPDIR":str(folder), "LANG":"en_US.UTF-8"}
        self.stderr = (folder/'runtime.log').open("w+")
        self.child = subprocess.Popen([str(CLI), 'app-server', '--stdio'],
            cwd=folder, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.stderr,
            env=env, bufsize=0)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.child.stdout, selectors.EVENT_READ)
        self.seq = 0
        self.buffer = b""

    def close(self):
        self.child.stdin.close()
        try:
            self.child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.child.terminate()
            self.child.wait(timeout=5)
        self.selector.close()
        self.stderr.close()

    def send(self, data):
        self.child.stdin.write(json.dumps({"jsonrpc":"2.0", **data}).encode()+b"\n")

    def call(self, method, **params):
        self.seq += 1
        self.send(dict(method=method, id=self.seq, params=params))
        end = time.monotonic() + 25
        while time.monotonic() < end:
            if b"\n" not in self.buffer:
                if not self.selector.select(max(0, end-time.monotonic())):
                    break
                part = os.read(self.child.stdout.fileno(), 65536)
                if not part:
                    self.stderr.seek(0)
                    raise RuntimeError(self.stderr.read()[-1500:])
                self.buffer += part
                continue
            raw, self.buffer = self.buffer.split(b"\n", 1)
            response = json.loads(raw)
            if 'method' in response:
                if 'id' in response:
                    raise RuntimeError("Unexpected request: " + response["method"])
                continue
            assert response.get("id") == self.seq, response
            if "error" in response:
                raise RuntimeError((method,response["error"]))
            return response["result"]
        raise TimeoutError(method)


def exercise(folder, disconnected=False):
    host = Runtime(folder)
    try:
        host.call('initialize', clientInfo=dict(name='sr_test',title='SR test', version='0.1'),
                  capabilities={"experimentalApi":True})
        host.send(dict(method="initialized"))
        thread = host.call("thread/start", cwd=str(folder), ephemeral=True, sandbox='read-only')
        ctx = {"threadId":thread["thread"]["id"]}
        servers = host.call("mcpServerStatus/list", **ctx, serverName=SERVER)["data"]
        if disconnected:
            assert not servers, servers
            print("Disconnected control: no probe in the same runtime profile")
            return
        assert len(servers) == 1 and servers[0]["name"] == SERVER, servers
        tools = servers[0]["tools"]
        assert set(tools)=={"search_library","read_passage","verify_quote"},servers
        print("Desktop runtime discovered:", ", ".join(sorted(tools)))

        def invoke(tool, **arguments):
            reply = host.call("mcpServer/tool/call", **ctx, server=SERVER, tool=tool, arguments=arguments)
            assert not reply.get("isError"), reply
            return json.loads(reply["content"][0]["text"])

        hits = invoke("search_library",query="shepherd")["matches"]
        assert len(hits)==2 and len({h['folder'] for h in hits})==2
        receipts = set()
        for hit in hits:
            page = invoke("read_passage",source_id=hit['source_id'],page=hit['pdf_page'])
            assert page["text"] == hit["text"] and page["pdf_page"] == 2
            receipt = page["receipt"]
            assert re.fullmatch(r'SR-[0-9A-F]{8}',receipt) and receipt not in receipts
            receipts.add(receipt)
            result = invoke('verify_quote',source_id=hit['source_id'],text=hit['text'])
            assert result['exact_match'] and result['pdf_pages']==[2]
            print(page['title'], 'PDF', page['pdf_page'], receipt, 'quote verified')
        assert invoke("search_library",query="absent")["matches"]==[]
        print("Missing source returned no hits")
        return receipts
    finally:
        host.close()


if __name__ == '__main__':
    print(subprocess.check_output([str(CLI),'--version'],text=True).strip())
    with TemporaryDirectory(prefix="測試 library ",dir=ROOT/'.build') as tmp:
        folder=Path(tmp)
        probe=folder/'Reader Probe'
        shutil.copy2(ROOT/'.build/smart-researcher-probe',probe)
        (folder/'config.toml').write_text(
            '[analytics]\nenabled = false\n[mcp_servers.'+SERVER+']\ncommand = '+json.dumps(str(probe),ensure_ascii=False)+'\n')
        first=exercise(folder)
        second=exercise(folder)
        assert first.isdisjoint(second)
        (folder/'config.toml').write_text('[analytics]\nenabled = false\n')
        exercise(folder, disconnected=True)
        print('PASS: isolated host restart and follow-ups without model calls')
