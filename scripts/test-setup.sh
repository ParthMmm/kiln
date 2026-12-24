#!/bin/sh
# setup, doctor and recipes with small stand-in files and a local HTTP server.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); server=
cleanup() { if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; fi; rm -rf "$d"; }
trap cleanup EXIT
mkdir -p "$d/www" "$d/home/recipes/files"
k="$here/bin/kiln"

mk() { head -c "$2" /dev/zero | tr '\0' "$3" >"$1"; }
mk "$d/www/base.bin" 4096 a
mk "$d/www/te.bin" 5120 b
mk "$d/www/vae.bin" 1024 c
mk "$d/www/tok.json" 2048 d
mk "$d/www/up.bin" 3072 e
cp "$d/www/up.bin" "$d/home/recipes/files/2xNomosUni_span_merged.safetensors"
mk "$d/www/builtin.bin" 3073 z
sha_of() { sha256sum "$1" | cut -d' ' -f1; }
size_of() { wc -c <"$1" | tr -d ' '; }
base_sha=$(sha_of "$d/www/base.bin"); base_size=$(size_of "$d/www/base.bin")
te_sha=$(sha_of "$d/www/te.bin"); te_size=$(size_of "$d/www/te.bin")
vae_sha=$(sha_of "$d/www/vae.bin"); vae_size=$(size_of "$d/www/vae.bin")
tok_sha=$(sha_of "$d/www/tok.json"); tok_size=$(size_of "$d/www/tok.json")
shipped_sha=$(sha_of "$d/home/recipes/files/2xNomosUni_span_merged.safetensors"); shipped_size=$(size_of "$d/home/recipes/files/2xNomosUni_span_merged.safetensors")
builtin_sha=$(sha_of "$d/www/builtin.bin"); builtin_size=$(size_of "$d/www/builtin.bin")

recipe() { # recipe OUT BASE_URL
  cat >"$1" <<R
{
  "name": "moss",
  "about": "Stand-in model files for the setup test.",
  "family": "moss_image",
  "vramGb": 11,
  "files": {
    "base": { "file": "base.bin", "folder": "diffusion_models", "url": "$2/base.bin", "sha256": "$base_sha", "bytes": $base_size, "license": "Apache-2.0" },
    "textEncoder": { "file": "te.bin", "folder": "text_encoders", "url": "$2/te.bin", "sha256": "$te_sha", "bytes": $te_size, "license": "Apache-2.0" },
    "vae": { "file": "vae.bin", "folder": "vae", "url": "$2/vae.bin", "sha256": "$vae_sha", "bytes": $vae_size, "license": "Apache-2.0" },
    "tokenizer": { "file": "tok.json", "folder": "text_encoders", "url": "$2/tok.json", "sha256": "$tok_sha", "bytes": $tok_size, "license": "Apache-2.0" },
    "upscaler": { "file": "2xNomosUni_span_merged.safetensors", "folder": "upscale_models", "sha256": "$shipped_sha", "bytes": $shipped_size, "license": "CC-BY-4.0", "shipped": true }
  },
  "defaults": { "width": 832, "height": 1216, "steps": 25, "cfg": 2.0, "cache": 0.8, "upscale": true },
  "limits": { "minSteps": 1, "maxSteps": 150 }
}
R
}

cat >"$d/server.py" <<'P'
import http.server, os, socketserver, sys
root, portfile, dropmarker = sys.argv[1], sys.argv[2], sys.argv[3]
logfile = os.path.join(os.path.dirname(portfile), "requests.log")
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **kw): super().__init__(*a, directory=root, **kw)
    def log_message(self, *a): pass
    def do_GET(self):
        path = self.translate_path(self.path)
        if not os.path.isfile(path):
            self.send_error(404); return
        with open(path, "rb") as f: data = f.read()
        size = len(data)
        rng = self.headers.get("Range")
        with open(logfile, "a") as log: log.write(f"{self.path} {rng}\n")
        start = 0
        if rng and rng.startswith("bytes="):
            try: start = int(rng.split("=", 1)[1].split("-", 1)[0])
            except ValueError: start = 0
            if start >= size:
                self.send_response(416); self.send_header("Content-Range", f"bytes */{size}"); self.end_headers(); return
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{size-1}/{size}")
            self.send_header("Content-Length", str(size - start))
            self.send_header("Accept-Ranges", "bytes")
            self.end_headers()
        else:
            self.send_response(200)
            self.send_header("Content-Length", str(size))
            self.send_header("Accept-Ranges", "bytes")
            self.end_headers()
        body = data[start:]
        if os.path.basename(path) == "base.bin" and start == 0 and os.path.exists(dropmarker):
            os.unlink(dropmarker)
            self.wfile.write(body[:max(1, size // 2)]); self.wfile.flush()
            self.close_connection = True
            return
        self.wfile.write(body)
class S(socketserver.ThreadingTCPServer): allow_reuse_address = True
srv = S(("127.0.0.1", 0), H)
with open(portfile, "w") as f: f.write(str(srv.server_address[1]))
srv.serve_forever()
P
python3 "$d/server.py" "$d/www" "$d/port" "$d/drop" &
server=$!
for _ in $(seq 100); do [ -s "$d/port" ] && break; sleep 0.05; done
port=$(cat "$d/port"); url="http://127.0.0.1:$port"
export KILN_HOME="$d/home"

# A fresh download, then a second run that leaves what is right alone.
D="$d/data"; mkdir -p "$D/recipes"; recipe "$D/recipes/moss.json" "$url"
KILN_DIR="$D" "$k" setup moss >"$d/fresh.out" 2>&1
grep -q 'total ' "$d/fresh.out" && grep -q 'Apache-2.0' "$d/fresh.out" && grep -q 'CC-BY-4.0' "$d/fresh.out"
cmp "$D/models/diffusion_models/base.bin" "$d/www/base.bin"
cmp "$D/models/text_encoders/te.bin" "$d/www/te.bin"
cmp "$D/models/vae/vae.bin" "$d/www/vae.bin"
cmp "$D/models/text_encoders/tok.json" "$d/www/tok.json"
cmp "$D/models/upscale_models/2xNomosUni_span_merged.safetensors" "$d/www/up.bin"
[ ! -e "$D/models/diffusion_models/base.bin.part" ]
touch -d '2001-01-01 00:00:00' "$D/models/diffusion_models/base.bin"
before=$(stat -c %Y "$D/models/diffusion_models/base.bin")
KILN_DIR="$D" "$k" setup moss >"$d/again.out" 2>&1
[ "$(stat -c %Y "$D/models/diffusion_models/base.bin")" = "$before" ]
grep -q 'already there' "$d/again.out"

# A download cut off half way resumes from the .part file.
D2="$d/data2"; mkdir -p "$D2/recipes"; recipe "$D2/recipes/moss.json" "$url"
touch "$d/drop"
if KILN_DIR="$D2" "$k" setup moss >"$d/drop.out" 2>&1; then echo "cut-off download accepted"; exit 1; fi
part="$D2/models/diffusion_models/base.bin.part"
[ -e "$part" ] && [ ! -e "$D2/models/diffusion_models/base.bin" ]
ps=$(size_of "$part"); [ "$ps" -gt 0 ] && [ "$ps" -lt "$base_size" ]
KILN_DIR="$D2" "$k" setup moss >"$d/resume.out" 2>&1
cmp "$D2/models/diffusion_models/base.bin" "$d/www/base.bin"
[ ! -e "$part" ]
grep -q '/base.bin bytes=' "$d/requests.log"

# A wrong hash fails, and a wrong file is kept until --replace.
D3="$d/data3"; mkdir -p "$D3/recipes"; recipe "$D3/recipes/moss.json" "$url"
zeros=0000000000000000000000000000000000000000000000000000000000000000
sed "s/$base_sha/$zeros/" "$D3/recipes/moss.json" >"$D3/recipes/badhash.json"
sed -i 's/"name": "moss"/"name": "badhash"/' "$D3/recipes/badhash.json"
if KILN_DIR="$D3" "$k" setup badhash >"$d/hash.out" 2>&1; then echo "wrong hash accepted"; exit 1; fi
[ ! -e "$D3/models/diffusion_models/base.bin" ]
D4="$d/data4"; mkdir -p "$D4/recipes" "$D4/models/diffusion_models"; recipe "$D4/recipes/moss.json" "$url"
printf 'wrong content' >"$D4/models/diffusion_models/base.bin"
if KILN_DIR="$D4" "$k" setup moss >"$d/wrong.out" 2>&1; then echo "wrong file accepted"; exit 1; fi
[ "$(cat "$D4/models/diffusion_models/base.bin")" = "wrong content" ]
grep -q -- '--replace' "$d/wrong.out"
KILN_DIR="$D4" "$k" setup --replace moss >"$d/replace.out" 2>&1
cmp "$D4/models/diffusion_models/base.bin" "$d/www/base.bin"
# A failed replace leaves the old file where it was.
D8="$d/data8"; mkdir -p "$D8/recipes" "$D8/models/diffusion_models"
recipe "$D8/recipes/moss.json" "$url"
sed "s/$base_sha/$zeros/" "$D8/recipes/moss.json" >"$D8/recipes/badhash.json"
sed -i 's/"name": "moss"/"name": "badhash"/' "$D8/recipes/badhash.json"
printf 'old content' >"$D8/models/diffusion_models/base.bin"
if KILN_DIR="$D8" "$k" setup --replace badhash >"$d/replace.fail" 2>&1; then echo "failed replace passed"; exit 1; fi
[ "$(cat "$D8/models/diffusion_models/base.bin")" = "old content" ]

# Not enough free disk space: nothing is downloaded.
D5="$d/data5"; mkdir -p "$D5/recipes" "$d/smallbin"; recipe "$D5/recipes/moss.json" "$url"
cat >"$d/smallbin/df" <<'E'
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "fake 1000 1000 0 100% /"
E
chmod +x "$d/smallbin/df"
if PATH="$d/smallbin:$PATH" KILN_DIR="$D5" "$k" setup moss >"$d/small.out" 2>&1; then echo "too little space accepted"; exit 1; fi
grep -qi 'disk space' "$d/small.out"
[ -z "$(find "$D5/models" -type f 2>/dev/null || true)" ]

# A recipe of the user wins over the one under KILN_HOME.
D6="$d/data6"; mkdir -p "$D6/recipes"; recipe "$D6/recipes/moss.json" "$url"
sed -e 's/base\.bin/builtin.bin/g' -e "s/$base_sha/$builtin_sha/g" -e "s/\"bytes\": $base_size/\"bytes\": $builtin_size/" "$D6/recipes/moss.json" >"$d/home/recipes/moss.json"
KILN_DIR="$D6" "$k" setup moss >"$d/win.out" 2>&1
[ -e "$D6/models/diffusion_models/base.bin" ] && [ ! -e "$D6/models/diffusion_models/builtin.bin" ]
KILN_DIR="$D6" "$k" recipes moss --json | jq -e '.files.base.file == "base.bin"' >/dev/null
KILN_DIR="$D6" "$k" recipes | grep -q '^moss:'

# Bad recipes name the field that is unknown or missing.
D7="$d/data7"; mkdir -p "$D7/recipes"
cat >"$D7/recipes/bad.json" <<'E'
{"name":"bad","about":"x","family":"x","vramGb":11,"files":{"base":{"file":"b","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"textEncoder":{"file":"t","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"vae":{"file":"v","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"tokenizer":{"file":"k","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"upscaler":{"file":"u","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"}},"defaults":{"width":832,"height":1216,"steps":25,"cfg":2.0,"cache":0.8,"upscale":true,"nonsense":1},"limits":{"minSteps":1,"maxSteps":150}}
E
if KILN_DIR="$D7" "$k" setup bad >"$d/bad.out" 2>&1; then echo "bad recipe accepted"; exit 1; fi
grep -q 'nonsense' "$d/bad.out"
cat >"$D7/recipes/missing.json" <<'E'
{"name":"missing","about":"x","family":"x","vramGb":11,"files":{"base":{"file":"b","folder":"f","url":"http://x","sha256":"aa","license":"MIT"},"textEncoder":{"file":"t","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"vae":{"file":"v","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"tokenizer":{"file":"k","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"},"upscaler":{"file":"u","folder":"f","url":"http://x","sha256":"aa","bytes":1,"license":"MIT"}},"defaults":{"width":832,"height":1216,"steps":25,"cfg":2.0,"cache":0.8,"upscale":true},"limits":{"minSteps":1,"maxSteps":150}}
E
if KILN_DIR="$D7" "$k" setup missing >"$d/missing.out" 2>&1; then echo "recipe missing a field accepted"; exit 1; fi
grep -q 'bytes' "$d/missing.out"
if KILN_DIR="$D7" "$k" recipes missing --json >"$d/recbad.out" 2>&1; then echo "bad recipe listed"; exit 1; fi
grep -q 'bytes' "$d/recbad.out"

# Stranger recipes: plain names and https urls are refused, with the field named.
python3 - "$D/recipes/moss.json" "$D7" <<'P'
import copy, json, os, sys
src, outdir = sys.argv[1], sys.argv[2]
base = json.load(open(src))
cases = [
    ("file_empty", lambda r: r["files"]["base"].__setitem__("file", ""), "file"),
    ("file_slash", lambda r: r["files"]["base"].__setitem__("file", "a/b"), "file"),
    ("file_dots", lambda r: r["files"]["base"].__setitem__("file", "a..b"), "file"),
    ("file_control", lambda r: r["files"]["base"].__setitem__("file", "a\u0001b"), "file"),
    ("folder_slash", lambda r: r["files"]["base"].__setitem__("folder", "a/b"), "folder"),
    ("folder_dots", lambda r: r["files"]["base"].__setitem__("folder", ".."), "folder"),
    ("folder_control", lambda r: r["files"]["base"].__setitem__("folder", "a\u007fb"), "folder"),
    ("url_http", lambda r: r["files"]["base"].__setitem__("url", "http://example.com/x"), "url"),
    ("url_file", lambda r: r["files"]["base"].__setitem__("url", "file:///tmp/x"), "url"),
]
for name, change, field in cases:
    r = copy.deepcopy(base)
    r["name"] = name
    change(r)
    with open(os.path.join(outdir, "recipes", name + ".json"), "w") as f:
        json.dump(r, f)
    with open(os.path.join(outdir, name + ".field"), "w") as f:
        f.write(field)
P
for f in "$D7"/*.field; do
  name=$(basename "$f" .field); field=$(cat "$f")
  if KILN_DIR="$D7" "$k" setup "$name" >"$d/refuse.out" 2>&1; then echo "accepted bad recipe $name"; exit 1; fi
  grep -q "$field" "$d/refuse.out"
done

# The official recipes parse, are listed, and use the shipped upscaler.
KILN_DIR="$D7" KILN_HOME="$here" "$k" recipes moss --json | jq -e '.name == "moss" and .files.base.file == "moss_image_sft_int8_convrot.safetensors" and .files.upscaler.shipped == true and (.files.upscaler | has("url") | not)' >/dev/null
mkdir -p "$d/empty"
KILN_DIR="$d/empty" KILN_HOME="$here" "$k" recipes --json | jq -e '(map(.name) | sort) == ["flux2-klein-4b","moss","z-image-turbo"] and all(.[]; .files.upscaler.shipped == true and .vramGb > 0)' >/dev/null
KILN_DIR="$d/empty" KILN_HOME="$here" "$k" recipes z-image-turbo --json | jq -e '.family == "z_image" and .vramGb == 6 and (.files | has("tokenizer") | not) and .defaults.sampler == "euler" and .defaults.scheduler == "discrete" and .defaults.shift == 3.0' >/dev/null
KILN_DIR="$d/empty" KILN_HOME="$here" "$k" recipes flux2-klein-4b --json | jq -e '.family == "flux2_klein" and .vramGb == 6 and (.files | has("tokenizer") | not) and .defaults.scheduler == "flux2" and .defaults.shift == 1.0' >/dev/null

# Doctor says ok for a complete machine, in text and JSON.
mkdir -p "$D/engine" "$d/fakebin"
for f in libstable-diffusion.so libcudart.so.13 libcublas.so.13 libcublasLt.so.13; do echo x >"$D/engine/$f"; done
cat >"$d/fakebin/nvidia-smi" <<'E'
#!/bin/sh
echo "Fake GPU, 580.00, 16384, ${FAKE_FREE:-15000}"
E
chmod +x "$d/fakebin/nvidia-smi"
export PATH="$d/fakebin:$PATH"
KILN_DIR="$D" "$k" doctor >"$d/doc.ok" 2>&1
[ -z "$(grep -v '^ok ' "$d/doc.ok" || true)" ]
! grep -qi apt "$d/doc.ok"
# A model file may be a link, as in many ComfyUI folders.
base_at=$(find "$D/models" -name base.bin | head -1); mv "$base_at" "$d/base.elsewhere"; ln -s "$d/base.elsewhere" "$base_at"
KILN_DIR="$D" "$k" doctor --json >"$d/doc.json"
jq -e '.ok == true and (.checks | length >= 10) and all(.checks[]; .ok)' "$d/doc.json" >/dev/null

# The recipe's vramGb sets the free VRAM doctor asks for.
python3 - "$D/recipes/moss.json" "$D/recipes/other.json" <<'P'
import json, sys
r = json.load(open(sys.argv[1])); r["name"] = "other"; r["vramGb"] = 6
json.dump(r, open(sys.argv[2], "w"))
P
if FAKE_FREE=7000 KILN_DIR="$D" "$k" doctor moss >"$d/doc.vram" 2>&1; then echo "doctor passed with too little VRAM"; exit 1; fi
grep -q '^fix vram:' "$d/doc.vram" && grep -q 'need 11 GB' "$d/doc.vram"
FAKE_FREE=7000 KILN_DIR="$D" "$k" doctor other --json | jq -e '.ok == true and any(.checks[]; .name == "vram" and .ok)' >/dev/null

# The engine fix names the build script.
mv "$D/engine/libstable-diffusion.so" "$D/engine/libstable-diffusion.so.tmp"
if KILN_DIR="$D" "$k" doctor --json >"$d/doc.engine"; then echo "doctor passed without the engine"; exit 1; fi
jq -e 'any(.checks[]; .name == "engine" and .ok == false and .fix == "scripts/build-engine.sh")' "$d/doc.engine" >/dev/null
mv "$D/engine/libstable-diffusion.so.tmp" "$D/engine/libstable-diffusion.so"

# A missing model file is reported with its fix, in text and JSON, and exits 1.
rm "$D/models/diffusion_models/base.bin"
if KILN_DIR="$D" "$k" doctor >"$d/doc.bad" 2>&1; then echo "doctor passed with a missing model"; exit 1; fi
grep -q '^fix model:base:' "$d/doc.bad" && grep -q 'kiln setup' "$d/doc.bad"
if KILN_DIR="$D" "$k" doctor --json >"$d/doc.bad.json"; then echo "doctor JSON passed with a missing model"; exit 1; fi
jq -e '.ok == false and any(.checks[]; (.name == "model:base" and .ok == false and (.fix | contains("kiln setup"))))' "$d/doc.bad.json" >/dev/null

# Missing commands are reported too.
mkdir -p "$d/bare"; cp "$d/fakebin/nvidia-smi" "$d/bare/nvidia-smi"
if PATH="$d/bare" KILN_DIR="$D" "$k" doctor --json >"$d/doc.bare" 2>&1; then echo "doctor passed without its commands"; exit 1; fi
jq -e 'any(.checks[]; (.name == "command:curl" and .ok == false and (.fix | contains("package manager")))) and (tostring | contains("apt") | not)' "$d/doc.bare" >/dev/null
echo "setup: ok"
