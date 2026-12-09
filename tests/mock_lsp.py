#!/usr/bin/env python3
"""Small stdio language server used by SIDE2's integration tests."""
import json
import sys
import time
from pathlib import Path
from urllib.parse import unquote, urlsplit

def send(packet):
    body=json.dumps(dict(packet,jsonrpc="2.0")).encode()
    sys.stdout.buffer.write(f"Content-Length: {len(body)}\r\n\r\n".encode()+body)
    sys.stdout.buffer.flush()

while True:
    header=sys.stdin.buffer.readline()
    if not header: break
    length=int(header.split(b":",1)[1])
    assert sys.stdin.buffer.readline()==b"\r\n"
    req=json.loads(sys.stdin.buffer.read(length))
    method=req["method"]
    args=req.get("params") or {}
    result=None
    if method=="initialize":
        result={"capabilities":{"hoverProvider":True,"definitionProvider":True,"completionProvider":{},"textDocumentSync":1}}
    elif method in ("textDocument/didOpen","textDocument/didChange"):
        doc=args["textDocument"]
        uri=doc["uri"]
        path=Path(unquote(urlsplit(uri).path))
        point={"line":0,"character":2}
        send({"method":"textDocument/publishDiagnostics","params":{"uri":uri,"version":doc["version"],"diagnostics":[{"range":{"start":point,"end":{"line":0,"character":3}},"severity":1,"message":"mock diagnostic"}]}})
    elif method=="textDocument/hover":
        if path.name=="delayed.cpp":
            path.with_suffix(".waiting").touch()
            until=time.monotonic()+2
            while not path.with_suffix(".release").exists() and time.monotonic()<until: time.sleep(.005)
        result={"contents":{"kind":"markdown","value":"mock hover"}}
    elif method=="textDocument/definition":
        pos={"line":1,"character":2}
        result=[{"uri":uri,"range":{"start":pos,"end":pos}}]
    elif method=="textDocument/completion":
        result={"items":[{"label":"result","detail":"mock completion","insertText":"Result"}]}
    elif method=="exit": break
    if "id" in req: send({"id":req["id"],"result":result})
