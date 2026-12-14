#!/bin/sh
# DeliveredNotListed: a pane- or field-delivered wake dictation never reaches triage (real deliverWakeDictation, fake tmux).
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 tests/core_sources.py segmenter Sources/voice-switch swiftc \
  -module-name voice_switch -package-name voice-switch tests/macos/PaneTriage/main.swift -o "${work}/pane-triage"
mkdir -p "${work}/fakebin"
# One pane %7 named codex. send-keys only records its arguments; display-message fails like no server.
cat > "${work}/fakebin/tmux" <<'EOF'
#!/bin/sh
case "$1" in
  list-panes)
    if [ ! -f "${TMUX_SENT}.seen" ]; then
      touch "${TMUX_SENT}.seen"
      exit 0
    fi
    printf '%%7\tcodex\tcodex\tcodex\n' ;;
  send-keys) printf '%s\n' "$*" >> "${TMUX_SENT}" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "${work}/fakebin/tmux"
env -u TYPESAFE_API_KEY -u JEV_API_KEY PATH="${work}/fakebin:${PATH}" TMUX_FAKEBIN="${work}/fakebin" \
  TMUX_SENT="${work}/sent" PANE_TRIAGE_JOURNAL="${work}/journal.jsonl" \
  "${work}/pane-triage"
