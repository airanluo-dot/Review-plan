"""A synthetic, loopback-only OpenAI-compatible HTTP fixture for ReviewPlan tests.

Never loads a model or contacts a service. It rejects unsolicited data rather
than echoing requests into CI output.
"""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Fixture(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reply(self, status, payload):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def allowed(self):
        return not self.headers.get("Cookie") and not self.headers.get("Authorization")

    def do_GET(self):
        if self.path == "/v1/models" and self.allowed():
            self.reply(200, {"data": [{"id": "reviewplan-synthetic"}]})
        else:
            self.reply(400, {})

    def do_POST(self):
        try:
            assert self.path == "/v1/chat/completions" and self.allowed()
            size = int(self.headers["Content-Length"])
            assert 0 < size <= 32768
            request = json.loads(self.rfile.read(size))
            assert set(request) == {"model", "temperature", "top_p", "max_tokens", "messages", "stream"}
            assert request["model"] == "reviewplan-synthetic" and request["stream"] is False
            assert len(request["messages"]) == 2
            assert [m["role"] for m in request["messages"]] == ["system", "user"]
            context = json.loads(request["messages"][1]["content"])
            assert context["sources"] == [{
                "index": 1,
                "text": "The slope is rise divided by run. Homework: solve exercise 3. Velocity means speed with direction."
            }]
            assert set(context) == {"task", "question", "sources"}
            assert "PRIVATE_SYNTHETIC_TITLE" not in json.dumps(request)
            question = context["question"]
            if question == "What is slope?":
                item = {"kind": "answer", "prompt": "What is slope?", "answer": "Rise divided by run", "sources": [1]}
            elif question == "Reject invented citation":
                item = {"kind": "answer", "prompt": question, "answer": "Fake", "sources": [999]}
            elif "作业" in context["task"]:
                item = {"kind": "homework", "prompt": "Solve exercise 3", "sources": [1]}
            elif "单词" in context["task"]:
                item = {"kind": "word", "prompt": "Velocity", "answer": "速度（含方向）", "sources": [1]}
            else:
                raise ValueError("Not a fixture case")
            self.reply(200, {"choices": [{
                "finish_reason": "stop",
                "message": {"content": json.dumps({"items": [item]}, ensure_ascii=False)}
            }]})
        except (AssertionError, KeyError, TypeError, ValueError):
            self.reply(400, {"error": "Fixture request was not accepted"})


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(server.server_port, flush=True)
        server.serve_forever()
