#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'find "$tmp" -depth -delete' EXIT
build=()
if command -v one-build >/dev/null; then build=(one-build); fi
${build[@]+"${build[@]}"} ../../node_modules/.bin/esbuild speech-worker.mjs --bundle --platform=node --format=esm --outfile="$tmp/worker.mjs"
node -p 'process.execPath' > "$tmp/node.path"
if [[ "${2:-}" == --latency ]]; then
  for phrase in 'What makes a good picnic?' 'What food travels well?' 'What if it rains?' 'Can we bring a dog?' 'How can we reduce waste?' 'What should we pack?'; do
    say -v Alex -r 155 -o "$tmp/voice.aiff" "$phrase"
    ffmpeg -v error -y -i "$tmp/voice.aiff" -af 'adelay=400,apad=pad_dur=1.5' -ar 16000 -ac 1 -f f32le "$tmp/$phrase.raw"
  done
  /usr/bin/time -l "$1" --latency "$tmp"
  exit
fi
for phrase in 'List tasks' 'What are my tasks' 'Stop' 'Orca stop' 'Hold production' 'Cancel'; do
  say -v Alex -r 145 -o "$tmp/voice.aiff" "$phrase"
  ffmpeg -v error -y -i "$tmp/voice.aiff" -af 'adelay=400,apad=pad_dur=1.5' -ar 16000 -ac 1 -f f32le "$tmp/voice.raw"
  python3 - "$tmp/voice.raw" "$phrase" <<'PY'
import json,base64,sys
with open(sys.argv[1],'rb') as f:
 while buf:=f.read(2048):
  print(json.dumps(dict(id=sys.argv[2],rate=16000,pcm=base64.b64encode(buf).decode())))
PY
done | node "$tmp/worker.mjs" | tee "$tmp/log"
python3 - "$tmp/log" <<'PY'
import json,sys,re
events=[json.loads(line) for line in open(sys.argv[1])]
assert len([e for e in events if e['kind']=='onset'])==6
clean=lambda s:re.sub('[^a-z]','',s.lower())
assert [clean(e['text']) for e in events if e['kind']=='final']==['listtasks','whataremytasks','stop','orcastop','holdproduction','cancel']
PY

if [[ -n "${1:-}" ]]; then "$1" --audio-log "$tmp/log"; fi
if [[ -n "${1:-}" ]]; then
python3 - "$1" <<'PY'
import json,subprocess,sys
with subprocess.Popen([sys.argv[1],"--orca-desktop"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as app:
 posted=answered=attempts=0
 for line in app.stdout:
  m=json.loads(line)
  method=m['method']
  p=m.get("params")
  if method=='bots.list':
   result=dict(bots=[dict(id="b",name="Store",hostId="local",chatSessionId="home",paused=False)])
  elif method=='agent.send':
   assert p==dict(id='orca_session_id:home',text='Fixture')
   attempts+=1
   result=dict(status='accepted',receipt=dict(requestId='wrong' if attempts==1 else m['id'],orcaSessionId='home'))
  elif method=='bots.groups.list':
   result=dict(groups=[dict(id="g",name="Tests",revision=3,members=[dict(botId="b")])])
  elif method=='bots.items.owner.list':
   result=dict(items=[dict(number=17,status="needs_you",question=dict(eventId="e2" if answered else "e1",text="Which color?"))])
  elif method=='bots.groups.send':
   assert p["groupId"]=="g" and p["revision"]==3 and p["followUps"]=="queue"
   result=dict(message=dict(groupId="g",id=p["messageId"]))
   posted+=1
  elif method=='bots.items.owner.comment':
   assert p["questionId"]=="e1" and p["item"]=="17" and p["text"]=="Blue"
   result=dict(eventId="e2")
   answered+=1
  else: raise AssertionError(method)
  print(json.dumps(dict(id=m["id"],result=result)),file=app.stdin,flush=True)
 assert app.wait(timeout=3)==0 and posted==answered==1 and attempts==2
 print("PASS: request ID mismatch rejection, native room revision, owner reply, stale question and no duplicate post")
PY
fi
