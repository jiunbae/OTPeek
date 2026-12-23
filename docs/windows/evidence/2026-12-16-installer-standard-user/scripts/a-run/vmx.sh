#!/bin/bash
# Runs on the hypervisor host (uses the QEMU guest agent; no SSH into the VM). Set VMID to the test VM id. vmx.sh push <hostfile> <winpath> | vmx.sh run <timeout> <winps1> [args...]
set -u
VM=${VMID:?set VMID to the test VM id}; NODE=$(hostname)
PY='import json,sys
d=json.load(open(sys.argv[1]))
def fx(s):
    try: return s.encode("latin-1").decode("cp949", errors="replace")
    except Exception: return s
sys.stdout.write(fx(d.get("out-data","")).replace("\r",""))
if d.get("err-data"): sys.stdout.write("STDERR:\n"+fx(d["err-data"]).replace("\r",""))
print("exitcode=%s exited=%s"%(d.get("exitcode"),d.get("exited")))'
case "$1" in
  push) pvesh create /nodes/$NODE/qemu/$VM/agent/file-write --file "$3" --encode 0 --content "$(base64 -w0 "$2")" >/dev/null && echo "pushed $3" ;;
  run) t=$2; shift 2
       qm guest exec $VM --timeout "$t" -- powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$@" > /tmp/otpeek-vmx.json
       python3 -c "$PY" /tmp/otpeek-vmx.json ;;
  ps) shift; qm guest exec $VM --timeout 120 -- powershell.exe -NoProfile -Command "$*" > /tmp/otpeek-vmx.json; python3 -c "$PY" /tmp/otpeek-vmx.json ;;
esac
