#!/bin/bash
# Boot code-server on 8888 as the desktop user (abc). Blank scaffold: no
# extension installs, no agent wiring - just the IDE on the standard port.
# Heredoc (hermes-webtop shape): the login shell is zsh, which would glob an
# unquoted '*' in --trusted-origins=* and abort the command with
# "no matches found" before code-server ever starts.
runuser -l abc <<'EOF'
nohup code-server --auth none --trusted-origins='*' --bind-addr 0.0.0.0:8888 > /tmp/codeserver.log 2>&1 &
EOF
