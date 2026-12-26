#!/bin/bash
# Run WalkieTales in an iPhone simulator, load test music, drive it through the remote API and take screenshots.
# Used by the GitHub Actions iOS workflow (macOS runner). Output: ios/shots/*.png and ios/shots/report.txt
set -u
cd "$(dirname "$0")"
APP=simbuild/Build/Products/Release-iphonesimulator/WalkieTales.app
BID=app.cardplayer.ios
mkdir -p shots
R=shots/report.txt
: > $R
log() { echo "$*" | tee -a $R; }

# A small-screen iPhone, like the iPhone 7 (4.7-inch, 375x667 points)
DEV=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
c=[x['udid'] for k,v in d.items() if 'iOS' in k for x in v if x['name'].startswith('iPhone SE')]
c=c or [x['udid'] for k,v in d.items() if 'iOS' in k for x in v if x['name'].startswith('iPhone')]
print(c[-1])")
log "simulator: $(xcrun simctl list devices | grep $DEV | head -1 | xargs)"
xcrun simctl boot "$DEV"
xcrun simctl bootstatus "$DEV" -b > /dev/null
xcrun simctl status_bar "$DEV" override --time "7:30" --batteryState charged --batteryLevel 100 2>/dev/null || true
xcrun simctl install "$DEV" "$APP"
SIMCTL_CHILD_WT_TEST_PIN=424242 xcrun simctl launch "$DEV" $BID > /dev/null
sleep 6
DATA=$(xcrun simctl get_app_container "$DEV" $BID data)
CARDS="$DATA/Documents/Cards"
log "app data: $DATA"

# test library: spoken "stories", a folder with a cover, and a radio station
mkdir -p "$CARDS/Bedtime Stories" "$CARDS/Dinosaur Songs" "$CARDS/Kids Radio"
say -o /tmp/a.aiff "Once upon a time, a little blue truck went for a drive in the countryside." && afconvert /tmp/a.aiff "$CARDS/Bedtime Stories/01 The Little Truck.m4a" -f m4af -d aac
say -o /tmp/b.aiff "The moon came up over the hill, and everyone said goodnight." && afconvert /tmp/b.aiff "$CARDS/Bedtime Stories/02 Goodnight Moon Hill.m4a" -f m4af -d aac
say -o /tmp/c.aiff "Stomp stomp stomp, the dinosaurs are dancing." && afconvert /tmp/c.aiff "$CARDS/Dinosaur Songs/Stomping Dinos.m4a" -f m4af -d aac
sips -s format jpeg ../companion/web/icon-512.png --out "$CARDS/Dinosaur Songs/cover.jpg" > /dev/null
printf '#EXTM3U\n#EXTINF:-1,Groove Salad\nhttps://ice1.somafm.com/groovesalad-128-mp3\n' > "$CARDS/Kids Radio/Groove Salad.m3u"

PIN=424242
log "pin read: ${PIN:+yes}"
B=http://127.0.0.1:8480
api() { curl -s -m 10 -H "X-Pin: $PIN" -H "Content-Type: application/json" "$@"; }
shot() { sleep "${2:-2}"; xcrun simctl io "$DEV" screenshot "shots/$1.png" > /dev/null 2>&1; log "shot: $1"; }

log "--- remote page served: $(curl -s -m 5 -o /dev/null -w '%{http_code}' $B/)"
log "--- no PIN gives: $(curl -s -m 5 -o /dev/null -w '%{http_code}' $B/api/status)"
sleep 3 # the https certificate is made in the background
log "--- https page: $(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1:8490/)"
log "--- https api: $(curl -sk -m 10 -o /dev/null -w '%{http_code}' -H "X-Pin: $PIN" https://127.0.0.1:8490/api/status)"
log "--- status: $(api $B/api/status | head -c 400)"
log "--- library: $(api $B/api/library | head -c 600)"
api -X POST -d '{"kid_name":"Riv"}' $B/api/settings > /dev/null
api -X POST -d '{"battery":"64"}' $B/api/ui > /dev/null # the simulator has no battery: pretend, to see the icon
shot 1-idle 2
log "--- play: $(api -X POST -d '{"folder":"Bedtime Stories"}' $B/api/play | head -c 300)"
shot 2-playing-letter-cover 3
log "--- play folder with cover: $(api -X POST -d '{"folder":"Dinosaur Songs"}' $B/api/play | head -c 200)"
shot 3-playing-cover 3
api -X POST -d '{"folder":"Bedtime Stories"}' $B/api/play > /dev/null
api -X POST -d '{"minutes":30}' $B/api/sleep > /dev/null
api -X POST -d '{"text":"Dinner is ready!"}' $B/api/message > /dev/null
api -X POST -d '{"battery":"80c"}' $B/api/ui > /dev/null
shot 4-message-and-sleep 2
api -X POST -d '{"battery":"12"}' $B/api/ui > /dev/null
shot 4b-battery-low 1
api -X POST -d '{"battery":"64"}' $B/api/ui > /dev/null
api -X POST -d '{"show":"tracks"}' $B/api/ui > /dev/null
shot 5-tracks 2
# every kind of tab plus Favourites: six buttons, the narrowest the bar gets (the labels must fit)
mkdir -p "$CARDS/Story Podcast" && cp "$CARDS/Dinosaur Songs/Stomping Dinos.m4a" "$CARDS/Story Podcast/Episode 1.m4a"
api -X POST -d '{"folder":"Story Podcast","category":"podcast"}' $B/api/folder/category > /dev/null
log "--- favourite: $(api -X POST -d '{"folder":"Dinosaur Songs","on":true}' $B/api/folder/favourite | head -c 120)"
api -X POST -d '{"show":"library"}' $B/api/ui > /dev/null
shot 6-library 3
api -X POST -d '{"show":"settings"}' $B/api/ui > /dev/null
shot 7-settings 2
api -X POST -d '{"show":"settings-sound"}' $B/api/ui > /dev/null
shot 7b-settings-sound 2
api -X POST -d '{"show":"none"}' $B/api/ui > /dev/null
log "--- radio: $(api -X POST -d '{"folder":"Kids Radio"}' $B/api/play | head -c 200)"
shot 8-radio 8
log "--- radio status: $(api $B/api/status | python3 -c 'import json,sys; s=json.load(sys.stdin); print("live",s["live"],"connecting",s["connecting"],"playing",s["playing"],"msg",s["message"])')"
log "--- screen off: $(api -X POST -d '{"off":true}' $B/api/screen | python3 -c 'import json,sys; print(json.load(sys.stdin)["screenOff"])')"
shot 9-screen-off 1
api -X POST -d '{"off":false}' $B/api/screen > /dev/null
api -X POST -d '{"show_volume":false,"browse":false}' $B/api/settings > /dev/null
shot 10-volume-and-library-hidden 2
api -X POST -d '{"show_volume":true,"browse":true}' $B/api/settings > /dev/null
# upload over the remote, like the companion does
say -o /tmp/u.aiff "This song was uploaded from the remote." && afconvert /tmp/u.aiff /tmp/u.m4a -f m4af -d aac
log "--- upload: $(curl -s -m 20 -X PUT -H "X-Pin: $PIN" --data-binary @/tmp/u.m4a "$B/api/upload?folder=Uploaded&name=Remote%20Song.m4a")"
log "--- library after upload: $(api $B/api/library | python3 -c 'import json,sys; print([(f["name"],f["tracks"]) for f in json.load(sys.stdin)["folders"]])')"
log "--- upload with a new emoji: $(curl -s -m 20 -X PUT -H "X-Pin: $PIN" --data-binary @/tmp/u.m4a "$B/api/upload?folder=Delete%20Me&name=%F0%9F%AA%AD%20The%20Fan.m4a")"
log "--- delete folder: $(api -X POST -d '{"folder":"Delete Me"}' $B/api/folder/delete | head -c 80)"
log "--- library after delete: $(api $B/api/library | python3 -c 'import json,sys; n=[f["name"] for f in json.load(sys.stdin)["folders"]]; print("Delete Me gone" if "Delete Me" not in n else "STILL THERE", n)')"
log "--- delete missing folder: $(api -X POST -d '{"folder":"Nope"}' $B/api/folder/delete)"
log "--- cover endpoint: $(curl -s -m 10 -o /tmp/cv.jpg -w '%{http_code} %{content_type}' -H "X-Pin: $PIN" "$B/api/cover?folder=Dinosaur%20Songs")"
log "--- small cover: $(curl -s -m 10 -D - -o /tmp/cvs.jpg -H "X-Pin: $PIN" "$B/api/cover?folder=Dinosaur%20Songs&w=360&v=1" | grep -i cache-control | tr -d '\r') $(wc -c < /tmp/cvs.jpg) bytes"
log "--- headphones fields: $(api $B/api/status | python3 -c 'import json,sys; s=json.load(sys.stdin); print("bluetooth",s.get("bluetooth"),"headphones",s.get("headphones"),"finding",s.get("finding"))')"
log "--- ring: $(api -X POST -d '{"on":true}' $B/api/find | python3 -c 'import json,sys; s=json.load(sys.stdin); print("finding",s["finding"],"msg",s["message"])')"
shot 11-ringing 2
log "--- stop ringing: $(api -X POST -d '{"on":false}' $B/api/find | python3 -c 'import json,sys; print("finding",json.load(sys.stdin)["finding"])')"
log "--- android update refused: $(curl -s -m 10 -X PUT -H "X-Pin: $PIN" --data-binary 'x' $B/api/update)"
api -X POST -d '{"headphones_button":false}' $B/api/settings > /dev/null
shot 12-no-headphones-button 2
api -X POST -d '{"headphones_button":true}' $B/api/settings > /dev/null
H='import json,sys; l=json.load(sys.stdin)["folders"]; print("played",sum(f["played"]>0 for f in l),"favourites",[f["name"] for f in l if f["favourite"]])'
log "--- history before: $(api $B/api/library | python3 -c "$H")"
log "--- clear history: $(api -X POST -d '{}' $B/api/history/clear | python3 -c 'import json,sys; s=json.load(sys.stdin); print("folder",s["folder"],"listened",s["listenedToday"])')"
log "--- history after (played 0, same favourites): $(api $B/api/library | python3 -c "$H")"
log "--- https log: $(xcrun simctl spawn "$DEV" log show --last 10m --style compact --predicate 'eventMessage CONTAINS "WalkieTales https"' 2>/dev/null | grep -v '^Timestamp' | tail -3 | tr '
' ' ')"
log "--- crashes: $(ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -ci walkie || echo 0)"
for f in $(ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -i walkie | head -1); do
  log "--- crash report $f:"
  python3 - ~/Library/Logs/DiagnosticReports/"$f" >> "$R" <<'PY'
import json, sys
raw = open(sys.argv[1]).read()
body = json.loads(raw.split(chr(10), 1)[1])  # .ips: a header line, then the report
print("  exception:", json.dumps(body.get("exception")), "| termination:", json.dumps(body.get("termination", {}).get("indicator") or body.get("termination")))
print("  asi:", json.dumps(body.get("asi"))[:400])
images = body.get("usedImages", [])
for t in body.get("threads", []):
    if t.get("triggered"):
        for fr in t.get("frames", [])[:14]:
            img = images[fr["imageIndex"]].get("name", "?") if fr.get("imageIndex", -1) < len(images) else "?"
            print("   ", img, fr.get("symbol", "?"), fr.get("sourceFile", ""), fr.get("sourceLine", ""))
PY
done
