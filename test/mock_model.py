"""Stand-in for Anthropic Messages and OpenAI Responses. 'RUN: cmd' makes the agent run cmd, and 'RULES?' says whether it was told about its container; other text reports what history it was sent."""
import json, re, socket, sys, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
def told(req):
    before, rules, after = json.dumps(req).partition("in a cathouse container")
    return "RULES: " + (("told" if "leave them alone." in after else "told a part") + "".join(", after " + word for word in re.findall(r"CODEWORD-[a-z]+", before)[:1]) if rules else "not told")
def text(c): return c if isinstance(c, str) else "\n".join(b.get("text", "") for b in c if b.get("type") == "text")
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def out(self, body, kind="application/json"):
        self.send_response(200); self.send_header("content-type", kind); self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self): self.out(b'{"data":[{"id":"claude-sonnet-5-6"},{"id":"gpt-6.3-astra"}]}')
    def openai(self, req):
        items = req["input"]
        last = next(m for m in reversed(items) if m.get("role") != "developer")
        content = "\n".join(b.get("text", "") for b in last.get("content", []) if isinstance(b, dict))
        command = re.findall(r"^RUN: (.+)$", content, re.M)
        ident = uuid.uuid4().hex
        session = re.search(r"session ID (\d+)", str(last.get("output", "")))
        if command or session:
            tool = next((t["name"] for t in req.get("tools", []) if t.get("name") in ("bash", "shell")), None)
            if command and tool:
                name, args = tool, {"command": command[-1]}
            elif session:
                name = "write_stdin"
                args = {"session_id": int(session[1]), "chars": "from-stdin\n", "yield_time_ms": 1000}
            else:
                name = "exec_command"
                args = {"cmd": command[-1], "yield_time_ms": 30000}
                shell = re.search(r"^SHELL: (.+)$", content, re.M)
                if shell: args["shell"] = shell[1]
                if "TTY:" in content: args.update(tty=True, yield_time_ms=200)
            item = dict(type="function_call", name=name, call_id="call_"+ident, id="fc_"+ident, arguments=json.dumps(args))
            offered = json.dumps(req.get("tools", []) + [x for x in items if "tools" in x])
            if not tool and re.search(r'"name": "exec"', offered):   # most models get one tool, which runs JavaScript in Codex's helper
                item = dict(type="custom_tool_call", name="exec", call_id="call_"+ident, id="ctc_"+ident, input=
                            f"const r = await tools.{name}({json.dumps(args)}); text(r.output); if (r.session_id) text('session ID ' + r.session_id);")
        else:
            if last.get("type", "").endswith("_call_output"):
                out = last["output"]
                result = "RESULT: " + (out if isinstance(out, str) else "\n".join(b.get("text", "") for b in out))
            else:
                users = [m for m in items if m.get("role") == "user"]
                result = told(req) if "RULES?" in content else "SEEN: " + ",".join(dict.fromkeys(re.findall(r"CODEWORD-\w+", json.dumps(users))))
            item = dict(type="message", id="msg_"+ident, role="assistant", content=[dict(type="output_text", text=result)])
        response = dict(id="resp_"+ident, model=req["model"], output=[item], status="completed")
        events = [dict(type="response.created", response={**response, "output": [], "status": "in_progress"}),
                  dict(type="response.output_item.done", output_index=0, item=item),
                  dict(type="response.completed", response=response)]
        self.out("".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode(), "text/event-stream")
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if self.path.endswith("/responses"): return self.openai(req)
        if "count_tokens" in self.path: return self.out(b'{"input_tokens":10}')
        msgs = [m for m in req.get("messages", []) if m["role"] == "user"]
        last = msgs[-1]["content"] if msgs else ""
        results = [b for b in last if b.get("type") == "tool_result"] if isinstance(last, list) else []
        runs = re.findall(r"^RUN: (.+)$", text(last), re.M); bash = next((t["name"] for t in req.get("tools", []) if t.get("name", "").lower() in ("bash","shell")), None)
        if "NEED_IMAGE" in text(last) and not any(b.get("type") == "image" for b in last if isinstance(b, dict)):
            runs = []
        write = re.search(r"^WRITE: (\S+) (.+)$", text(last), re.M)
        if results:
            c = results[0].get("content", ""); block = {"type": "text", "text": "RESULT: " + text(c)}
        elif write and any(t.get("name") == "write" for t in req.get("tools", [])):
            block = dict(type="tool_use", id="toolu_" + uuid.uuid4().hex[:20], name="write",
                         input=dict(path=write[1], content=write[2]))
        elif runs and bash:
            block = {"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:20], "name": bash, "input": {"command": runs[-1]} if bash == "shell" else {"command": runs[-1], "description": "Run the test command"}}
        else:
            seen = re.findall(r"CODEWORD-\w+", json.dumps(msgs)); block = {"type": "text", "text": told(req) if "RULES?" in text(last) else "SEEN: " + ",".join(dict.fromkeys(seen))}
        stop = "tool_use" if block["type"] == "tool_use" else "end_turn"
        msg = {"id": "msg_" + uuid.uuid4().hex[:20], "type": "message", "role": "assistant", "model": req.get("model", "mock"), "stop_sequence": None, "usage": {"input_tokens": 10, "output_tokens": 5}}
        if not req.get("stream"): return self.out(json.dumps({**msg, "content": [block], "stop_reason": stop}).encode())
        if stop == "tool_use": start, delta = {**block, "input": {}}, {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
        else: start, delta = {"type": "text", "text": ""}, {"type": "text_delta", "text": block["text"]}
        ev = [{"type": "message_start", "message": {**msg, "content": [], "stop_reason": None}}, {"type": "content_block_start", "index": 0, "content_block": start}, {"type": "content_block_delta", "index": 0, "delta": delta}, {"type": "content_block_stop", "index": 0}, {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 5}}, {"type": "message_stop"}]
        self.out("".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in ev).encode(), "text/event-stream")
class Server(ThreadingHTTPServer): address_family = socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET
Server((sys.argv[1], int(sys.argv[2])), H).serve_forever()
