"""Installed host smoke only. No project, Blender, Python SDK or handshake needed."""
import base64
import hashlib
import json
import sys
import urllib.request


def call(method, **params):
    params["_meta"] = {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                       "io.modelcontextprotocol/clientInfo": {"name": "package-test", "version": "1"},
                       "io.modelcontextprotocol/clientCapabilities": {}}
    headers = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json",
               "MCP-Protocol-Version": "2026-07-28", "MCP-Method": method}
    if "name" in params:
        headers["MCP-Name"] = params["name"]
    if method == "resources/read":
        headers["MCP-Name"] = params["uri"]
    rpc = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
    request = urllib.request.Request(f"http://127.0.0.1:{int(sys.argv[1])}/mcp", json.dumps(rpc).encode(), headers)
    try:
        response = urllib.request.urlopen(request, timeout=20)
    except urllib.error.HTTPError as error:
        raise ValueError(f"{method}: {error.read(1024)!r}") from error
    with response:
        if response.headers.get_content_type() == "application/json":
            return json.load(response)["result"]
        for line in response:
            if line.startswith(b"data:") and line[5:].strip():
                message = json.loads(line[5:])
                if message.get("id") == 1:
                    return message["result"]
    raise ValueError(f"No {method} response")


with open(sys.argv[2], encoding="utf-8") as file:
    guide = json.load(file)
info = call("server/discover")
assert "io.modelcontextprotocol/skills" in info["capabilities"]["extensions"]
skills = call("skills/list")["skills"]
assert len(skills) == 8
shot = call("tools/call", name="recipe_study", arguments={"request": dict(guide["shot"], dryRun=True)})
plan = json.loads(shot["content"][0]["text"])
assert plan["index"][1]["camera"]["pose"]["at"][0] == -2.21875
assert plan["review"]["kind"] == "plan" and not plan["review"]["captures"]
move = dict(guide["shot"], dryRun=True)
move["shot"] = dict(move["shot"], count=30, via=[{"frame": 24, "pose": "left"}],
                    window={"start": 24, "count": 6})
window = call("tools/call", name="recipe_study", arguments={"request": move})
late = json.loads(window["content"][0]["text"])
assert late["index"][0]["camera"]["frame"] == 24
assert late["review"]["track"]["length"] == 30
project = call("tools/call", name="project_check", arguments={"request":guide["project"]})
assert project["structuredContent"]["pass"]
stale = dict(guide["project"], package="wrong")
assert not call("tools/call", name="project_check", arguments={"request":stale})["structuredContent"]["pass"]
assembly = call("tools/call", name="recipe_study", arguments={"request": dict(guide["assembly"], dryRun=True, review=True)})
assert json.loads(assembly["content"][0]["text"])["review"]["kind"] == "plan"
assert json.loads(assembly["content"][0]["text"])["impact"]["assemblies.beacon.objects.lamp.at"] == [1]
library = call("tools/call", name="recipe_study", arguments={"request": dict(guide["library"], dryRun=True)})
assert json.loads(library["content"][0]["text"])["impact"]["materials.jade"] == [0]
scene = call("tools/call", name="recipe_study", arguments={"request": dict(guide["scene"], dryRun=True)})
assert not scene.get("isError") and "beacon.amber" in scene["content"][0]["text"]
for skill in skills:
    uri = skill["uri"]
    manifest = call("skills/get", uri=uri)
    entry = call("resources/read", uri=uri)["contents"][0]
    data = entry["text"].encode() if "text" in entry else base64.b64decode(entry["blob"])
    assert guide["skills"][skill["frontmatter"]["name"]].encode() in data
    assert "sha256:" + hashlib.sha256(data).hexdigest() == skill["resources"][0]["digest"]
    assert uri in json.dumps(manifest)
result = call("tools/call", name="recipe_study", arguments={"request": dict(guide["example"], dryRun=True)})
assert json.loads(result["content"][0]["text"])["index"][1]["target"] == "shield.cool"
