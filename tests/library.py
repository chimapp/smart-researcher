"""End-to-end packaged PDF worker and reader tests in a disposable profile."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import sqlite3
import subprocess
import tempfile
import desktop

ROOT = Path(__file__).resolve().parents[1]
HELPERS = ROOT / "dist/Smart Researcher.app/Contents/Helpers"
SERVER = HELPERS / "smart-researcher"
DRIVER = ROOT / ".build/bin/driver"


def test(home, use_desktop):
    library = home/"研究 資料庫"
    profile = home/"state"
    env = dict(os.environ, SR_TEST_HOME=str(profile), SR_TEST_READER=str(HELPERS/"PDFReader"))

    def scan(step, folder=library):
        return subprocess.check_output([DRIVER,step,folder],env=env,timeout=25,text=True).strip()

    def invoke(tool, error=False, **args):
        message = dict(jsonrpc="2.0",method="tools/call",id=1,params=dict(name=tool,arguments=args))
        out = subprocess.run([SERVER],env=env,capture_output=True,timeout=10,check=True,
                             text=True,input=json.dumps(message)+"\n")
        result = json.loads(out.stdout)["result"]
        assert result["isError"] == error, result
        body = result["content"][0]["text"]
        assert str(home) not in body
        return body if error else json.loads(body)

    def search(query,**args):
        return invoke("search_library",query=query,**args)["matches"]

    def check_quote(call,text):
        return call("verify_quote",quotes=[dict(source_id=source,text=text)])["results"][0]

    invoke("search_library",True,query="soil")
    scan("fixtures")
    subprocess.run([ROOT/".build/bin/model-test",library],env=env,timeout=30,check=True)
    scan("blank")
    (library/"broken.pdf").write_bytes(b"broken")
    (library/"book.mobi").write_bytes(b"unsupported")
    (library/"book.epub").write_bytes(b"unsupported")
    external=home/"External"
    scan("add",external)
    (library/"outside.pdf").symlink_to(external/"New work.pdf")
    (library/"linked").symlink_to(external,target_is_directory=True)
    original=library/"03 Land/Soil.pdf"
    before=hashlib.sha256(original.read_bytes()).digest()
    scan("select")
    assert scan("scan")=="6"
    assert scan("scan")=="0"
    info=invoke("search_library",query="soil")["coverage"]
    assert info["searchable_files"] == 3 and info["total_files"] == 7, info
    # A blank page is checked for scanned text, then no longer reported.
    assert info["unreadable_formats"]==1 and info["files_with_warnings"]==4, info
    assert not search("covenant")
    hits=search("shepherd")
    assert len(hits)==2 and len(search("shepherd",folder="評論"))==1
    source=search("soil")[0]["source_id"]
    assert search("soil time")[0]["source_id"]==source
    reading=invoke("read_passage",source_id=source,page=2)
    assert reading["text"]=="The fallow field gives the soil time to recover."
    assert invoke("read_passage",source_id=source,page=2,offset=4)["text"].startswith("fallow")
    assert check_quote(invoke,"fallow field")["pdf_pages"]==[2]
    assert not check_quote(invoke,"Fallow")["exact_match"]
    for invalid in [True,0,3,-2,"2",2.2]:
        invoke("read_passage",True,source_id=source,page=invalid)
    invoke("read_passage",True,source_id="../outside.pdf",page=1)
    invoke("search_library",True,query="test",filename="/etc/hosts")
    invoke("search_library",True,query="*")
    invoke("write_file",True,path="ignored")
    print("PASS: PDFKit, nested folders, malformed PDFs, blank scans, exact quote, invalid arguments")
    scan("add")
    assert scan("scan")=="1"
    old=search("covenant")[0]["source_id"]
    scan("replace")
    invoke("read_passage",True,source_id=old,page=1)
    assert not search("covenant")
    assert scan("scan")=="1"
    assert search("migration")[0]["source_id"]!=old
    (library/"New work.pdf").unlink()
    assert not search("migration")
    scan("scan")
    library.rename(home/"offline")
    invoke("search_library",True,query="soil")
    (home/"offline").rename(library)
    assert hashlib.sha256(original.read_bytes()).digest()==before
    print("PASS: no reindex for unchanged PDFs, add, revision invalidation, delete, offline, links")
    if use_desktop:
        # Use the real bundled host with just our temporary configuration.
        (home/"config.toml").write_text(
            '[analytics]\nenabled = false\n[mcp_servers.smart_researcher]\ncommand = '+
            json.dumps(str(SERVER),ensure_ascii=False)+'\nenv = { SR_TEST_HOME = '+
            json.dumps(str(profile),ensure_ascii=False)+' }\n')
        for i in range(2):
            host=desktop.Runtime(home)
            try:
                host.call("initialize", clientInfo=dict(name="sr_mvp",title="SR MVP",version="0.2"),
                          capabilities={"experimentalApi":True})
                host.send(dict(method="initialized"))
                tid=host.call("thread/start",cwd=str(home),ephemeral=True,sandbox="read-only")["thread"]["id"]
                tools=host.call("mcpServerStatus/list",threadId=tid,serverName="smart_researcher")["data"][0]["tools"]
                assert set(tools)=={"search_library","read_passage","verify_quote"}
                def live(name,**args):
                    reply=host.call("mcpServer/tool/call",threadId=tid,server="smart_researcher",tool=name,arguments=args)
                    assert not reply.get("isError"),reply
                    return json.loads(reply["content"][0]["text"])
                assert len(live("search_library",query="shepherd")["matches"])==2
                assert live("read_passage",source_id=source,page=2)["text"]==reading["text"]
                assert check_quote(live,"soil")["exact_match"]
                print("PASS: packaged tools via ChatGPT runtime",i+1)
            finally:
                host.close()
    scan("select",external)
    invoke("read_passage",True,source_id=source,page=2)
    scan("scan",external)
    assert not search("soil") and search("covenant")
    scan("forget")
    invoke("search_library",True,query="covenant")
    assert original.exists()
    with sqlite3.connect(profile/"library.sqlite") as db:
        assert db.execute("select count(*) from documents").fetchone()[0] == 0
        assert db.execute("select count(*) from text_search_data where id>10").fetchone()[0]==0
    print("PASS: switch library and forget without modifying originals")


if __name__=="__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--desktop", action="store_true", help="Require the installed ChatGPT runtime")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=ROOT/".build",prefix="library 測試 ") as workspace:
        test(Path(workspace), args.desktop)
