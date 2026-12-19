#!/bin/bash
# Measures the Mac app's memory on the test Mac (docs/memory-usage.md).
#
#   scripts/measure-memory.sh LABEL PATH/TO/Aktar.app [RUNS] [SETTLE_SECONDS]
#
# Runs from this Mac and drives the test Mac over SSH (never runs the app
# here). Copies the app to ~/AktarQA/mem/LABEL there, then for each run:
# quits any Aktar, launches the copy in the background (as at login: no
# window, nothing opened) and records the physical footprint (vmmap
# --summary, the same number as Activity Monitor's "Memory") after each of
#
#   a-idle      SETTLE seconds after launch
#   b-panel     the menu bar panel opened once and closed again
#   c-windows   Settings opened and closed, then the Library window opened
#               and closed
#   d-upload    one PNG uploaded through the local API (only when a QA S3
#               server answers on the test Mac's 127.0.0.1:9000 and the
#               app has a destination there; otherwise skipped)
#
# and prints the median per state. Raw numbers go to dist/memory/LABEL.tsv,
# `footprint` reports per run and state to dist/memory/LABEL/.
#
# Needs: key-based SSH to the test Mac (MEM_HOST), Accessibility for
# /usr/libexec/sshd-keygen-wrapper there (to press the menu bar item and
# close windows), and the local API token in ~/.config/aktar/cli.json
# there for the upload step.
set -euo pipefail

LABEL=${1:?label}
APP=${2:?path to Aktar.app}
RUNS=${3:-3}
SETTLE=${4:-30}
HOST=${MEM_HOST:-mt0102@mac-mt-0102-2.local}
BUNDLE=com.getaktar.mac
REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT="$REPO/dist/memory"
mkdir -p "$OUT/$LABEL"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST")

remote() { "${SSH[@]}" "$@"; }

echo "== copying $APP to $HOST:~/AktarQA/mem/$LABEL"
TMPZIP=$(mktemp -d)/Aktar.zip
ditto -c -k --keepParent "$APP" "$TMPZIP"
remote "mkdir -p ~/AktarQA/mem/$LABEL && rm -rf ~/AktarQA/mem/$LABEL/Aktar.app"
scp -q "$TMPZIP" "$HOST:AktarQA/mem/$LABEL/Aktar.zip"
remote "cd ~/AktarQA/mem/$LABEL && ditto -x -k Aktar.zip . && rm Aktar.zip"
rm -rf "$(dirname "$TMPZIP")"
REMOTE_APP="\$HOME/AktarQA/mem/$LABEL/Aktar.app"

echo "== building the accessibility helper"
scp -q "$REPO/scripts/memory/mem-ax.swift" "$HOST:AktarQA/mem/mem-ax.swift"
remote 'cd ~/AktarQA/mem && { [ mem-ax -nt mem-ax.swift ] || swiftc -O -o mem-ax mem-ax.swift; }'

quit_aktar() {
    remote "pids=\$(pgrep -x Aktar || true); [ -z \"\$pids\" ] && exit 0; kill \$pids; for i in \$(seq 1 50); do pgrep -x Aktar >/dev/null || exit 0; sleep 0.2; done; kill -9 \$(pgrep -x Aktar) 2>/dev/null; true"
}

# Prints "footprint_mb peak_mb" and keeps the full footprint report.
measure() { # run state
    remote "pid=\$(pgrep -x Aktar | head -1); footprint -p \$pid > ~/AktarQA/mem/$LABEL/fp-$1-$2.txt 2>&1; vmmap --summary \$pid 2>/dev/null | awk '/^Physical footprint:/{f=\$3} /^Physical footprint \\(peak\\):/{p=\$4} END{print f, p}'"
    scp -q "$HOST:AktarQA/mem/$LABEL/fp-$1-$2.txt" "$OUT/$LABEL/" || true
}

to_mb() { # 124.5M / 1.2G / 900K -> MB
    awk -v v="$1" 'BEGIN{n=v+0; u=substr(v,length(v)); if(u=="G")n*=1024; else if(u=="K")n/=1024; printf "%.1f", n}'
}

# The PNG for the upload step (MEM_UPLOAD_PNG on the test Mac).
remote "[ -f ~/AktarQA/mem/upload.png ] || cp ${MEM_UPLOAD_PNG:-~/AktarQA/test.png} ~/AktarQA/mem/upload.png 2>/dev/null || true"
UPLOAD_DEST=$(remote "curl -s -m 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:9000/ || true")

printf "run\tstate\tfootprint_mb\tpeak_mb\n" > "$OUT/$LABEL.tsv"
for run in $(seq 1 "$RUNS"); do
    echo "== run $run/$RUNS"
    quit_aktar
    remote "open -g -a $REMOTE_APP"
    sleep "$SETTLE"
    # What's on screen after launch (SwiftUI may show a window by itself).
    remote "~/AktarQA/mem/mem-ax windows $BUNDLE" | sed 's/^/   /' | tee -a "$OUT/$LABEL/windows.txt"
    read -r f p <<<"$(measure "$run" a-idle)"
    printf "%s\ta-idle\t%s\t%s\n" "$run" "$(to_mb "$f")" "$(to_mb "$p")" | tee -a "$OUT/$LABEL.tsv"

    remote "~/AktarQA/mem/mem-ax status $BUNDLE >/dev/null; sleep 3; ~/AktarQA/mem/mem-ax status $BUNDLE >/dev/null"
    sleep "$SETTLE"
    read -r f p <<<"$(measure "$run" b-panel)"
    printf "%s\tb-panel\t%s\t%s\n" "$run" "$(to_mb "$f")" "$(to_mb "$p")" | tee -a "$OUT/$LABEL.tsv"

    remote "open -g -a $REMOTE_APP aktar://settings; sleep 5; ~/AktarQA/mem/mem-ax close $BUNDLE >/dev/null; sleep 2; open -g -a $REMOTE_APP aktar://library; sleep 5; ~/AktarQA/mem/mem-ax close $BUNDLE >/dev/null"
    sleep "$SETTLE"
    read -r f p <<<"$(measure "$run" c-windows)"
    printf "%s\tc-windows\t%s\t%s\n" "$run" "$(to_mb "$f")" "$(to_mb "$p")" | tee -a "$OUT/$LABEL.tsv"

    # c-windows also closes a window SwiftUI opened at launch.
    if [ "$UPLOAD_DEST" != "000" ] && [ -n "$UPLOAD_DEST" ]; then
        result=$(remote 'T=$(python3 -c "import json,os;print(json.load(open(os.path.expanduser(\"~/.config/aktar/cli.json\")))[\"token\"])"); \
            D=$(curl -s -H "Authorization: Bearer $T" http://127.0.0.1:47913/v1/destinations | python3 -c "import json,sys;print(next((d[\"id\"] for d in json.load(sys.stdin)[\"destinations\"] if \"127.0.0.1:9000\" in (d.get(\"endpoint\") or \"\")),\"\"))"); \
            [ -n "$D" ] || { echo "no QA S3 destination"; exit 0; }; \
            curl -s -m 60 -o /dev/null -w "%{http_code}" -X POST -H "Authorization: Bearer $T" --data-binary @$HOME/AktarQA/mem/upload.png "http://127.0.0.1:47913/v1/uploads?filename=mem-$RANDOM.png&destinationId=$D"')
        echo "   upload: $result"
        case "$result" in 2??) ;; *) echo "   upload failed, d-upload skipped"; continue ;; esac
        sleep "$SETTLE"
        read -r f p <<<"$(measure "$run" d-upload)"
        printf "%s\td-upload\t%s\t%s\n" "$run" "$(to_mb "$f")" "$(to_mb "$p")" | tee -a "$OUT/$LABEL.tsv"
    fi
done
quit_aktar

echo "== median footprint (MB) over $RUNS runs, $LABEL"
awk -F'\t' 'NR>1{v[$2]=v[$2]" "$3; pk[$2]=pk[$2]" "$4}
    function med(s,  a,n,i,j,t){n=split(s,a," "); for(i=1;i<=n;i++)for(j=i+1;j<=n;j++)if(a[j]+0<a[i]+0){t=a[i];a[i]=a[j];a[j]=t} return (n%2)?a[(n+1)/2]:(a[n/2]+a[n/2+1])/2}
    END{for(s in v) printf "%-10s %7.1f   (peak %.1f)\n", s, med(v[s]), med(pk[s])}' "$OUT/$LABEL.tsv" | sort
