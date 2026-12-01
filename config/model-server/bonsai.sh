#!/bin/sh
# Ternary Bonsai 2.5 27B on PrismML's llama.cpp, for pi (sandbox and Mac).
#   ~/bonsai/bonsai.sh start | stop | restart | status | log
# OpenAI-compatible API on http://127.0.0.1:8080/v1 (this Mac only; the pi sandbox
# reaches it through the pi-llama-proxy container as llama.internal:8080).
# It holds ~11.3 GB of memory while running and has no idle unload: stop it when done.
set -e
DIR="$HOME/bonsai"
BIN="$DIR/bin/llama-server"
MODEL="$DIR/models/Ternary-Bonsai-2.5-27B-PQ2_0.gguf"
PIDFILE="$DIR/llama-server.pid"
LOG="$DIR/logs/llama-server.log"
PORT=8080

running() { [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }

start() {
  if running; then echo "already running (pid $(cat "$PIDFILE"))"; return; fi
  [ -f "$MODEL" ] || { echo "model missing: $MODEL" >&2; exit 1; }
  # Settings from PrismML's docs (docs.prismml.com/models/bonsai-27b):
  #  - 128k context (131072), KV cache in 8 bit (~4 GB instead of ~8 GB), one slot so all of it is
  #    one conversation, no extra RAM prompt cache;
  #  - thinking-mode sampling, min_p 0 given explicitly (llama.cpp defaults to 0.05);
  #  - Bonsai's template knows only reasoning efforts "medium" and "xhigh" ("low" is not
  #    supported); anything else (pi's high, low, ...) becomes xhigh instead of an error;
  #  - max_tokens raised to 16384 when a client asks for less, so thinking has room;
  #  - thinking capped at 4000 tokens per reply (~6 min at ~11 tokens/s): on 2026-11-25 single
  #    thinking stretches ran 13,000-20,000 characters (9-13 min), often in circles. At the cap
  #    the model is told to act; it can think again in its next step.
  nohup "$BIN" -m "$MODEL" --alias bonsai-2.5-27b \
    --host 127.0.0.1 --port $PORT \
    -ngl all -fa on -c 131072 -ctk q8_0 -ctv q8_0 -np 1 --cache-ram 0 \
    --jinja --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0 \
    --reasoning-effort-allow medium,xhigh --reasoning-effort-fallback xhigh \
    --reasoning-max-tokens-floor 16384 \
    --reasoning-budget 4000 \
    --reasoning-budget-message "Thinking time is up. Act now: run a check, read the code you need, or write down what you have." \
    >>"$LOG" 2>&1 &
  echo $! >"$PIDFILE"
  printf 'loading'
  i=0
  until curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; do
    if ! running; then echo; echo "failed to start, see $LOG" >&2; tail -20 "$LOG" >&2; exit 1; fi
    i=$((i + 1)); [ $i -gt 180 ] && { echo; echo "not ready after 3 min, see $LOG" >&2; exit 1; }
    printf '.'; sleep 1
  done
  echo " ready on http://127.0.0.1:$PORT/v1 (pid $(cat "$PIDFILE"))"
}

stop() {
  if running; then kill "$(cat "$PIDFILE")"; echo "stopped"; else echo "not running"; fi
  rm -f "$PIDFILE"
}

case "$1" in
  start) start ;;
  stop) stop ;;
  restart) stop; sleep 1; start ;;
  status) if running; then echo "running (pid $(cat "$PIDFILE"))"; curl -s "http://127.0.0.1:$PORT/health"; echo; else echo "not running"; fi ;;
  log) tail -f "$LOG" ;;
  *) echo "usage: $0 start|stop|restart|status|log" >&2; exit 2 ;;
esac
