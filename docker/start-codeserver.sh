#!/bin/bash
# Boot code-server on 8888 as the desktop user (abc). Blank scaffold: no
# extension installs, no agent wiring - just the IDE on the standard port.
runuser -l abc -c 'nohup code-server --auth none --trusted-origins=* --bind-addr 0.0.0.0:8888 > /tmp/codeserver.log 2>&1 &'
