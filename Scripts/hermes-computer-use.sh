#!/bin/bash
# Desktop preset; does not change the default chat model or credentials.
set -euo pipefail
if ! pgrep -x AgentCUAApp >/dev/null; then
    open -g "/Applications/Computer Use.app" --args --background
fi
exec "$HOME/.local/bin/hermes" chat --model deepseek-v4.1-flash --skills agent-computer-use-pip "$@"
