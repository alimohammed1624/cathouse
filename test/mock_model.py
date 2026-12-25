"""Stand-in for the Anthropic Messages API. 'RUN: cmd' makes the agent run cmd; other text reports what history it was sent."""
import json, re, sys, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
def text(c): return c if isinstance(c, str) else "\n".join(b.get("text", "") for b in c if b.get("type") == "text")
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def out(self, body, kind="application/json"):
        self.send_response(200); self.send_header("content-type", kind); self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self): self.out(b'{"data":[]}')
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if "count_tokens" in self.path: return self.out(b'{"input_tokens":10}')
        msgs = [m for m in req.get("messages", []) if m["role"] == "user"]
        last = msgs[-1]["content"] if msgs else ""
        results = [b for b in last if b.get("type") == "tool_result"] if isinstance(last, list) else []
        runs = re.findall(r"^RUN: (.+)$", text(last), re.M); has_bash = any(t.get("name") == "Bash" for t in req.get("tools", []))
        if results:
            c = results[0].get("content", ""); block = {"type": "text", "text": "RESULT: " + text(c)}
        elif runs and has_bash:
            block = {"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:20], "name": "Bash", "input": {"command": runs[-1], "description": "Run the test command"}}
        else:
            seen = re.findall(r"CODEWORD-\w+", json.dumps(msgs)); block = {"type": "text", "text": "SEEN: " + ",".join(dict.fromkeys(seen))}
        stop = "tool_use" if block["type"] == "tool_use" else "end_turn"
        msg = {"id": "msg_" + uuid.uuid4().hex[:20], "type": "message", "role": "assistant", "model": req.get("model", "mock"), "stop_sequence": None, "usage": {"input_tokens": 10, "output_tokens": 5}}
        if not req.get("stream"): return self.out(json.dumps({**msg, "content": [block], "stop_reason": stop}).encode())
        if stop == "tool_use": start, delta = {**block, "input": {}}, {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
        else: start, delta = {"type": "text", "text": ""}, {"type": "text_delta", "text": block["text"]}
        ev = [{"type": "message_start", "message": {**msg, "content": [], "stop_reason": None}}, {"type": "content_block_start", "index": 0, "content_block": start}, {"type": "content_block_delta", "index": 0, "delta": delta}, {"type": "content_block_stop", "index": 0}, {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 5}}, {"type": "message_stop"}]
        self.out("".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in ev).encode(), "text/event-stream")
ThreadingHTTPServer((sys.argv[1], int(sys.argv[2])), H).serve_forever()
