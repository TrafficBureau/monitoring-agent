#!/usr/bin/env bash
# Збирає install.sh з src/install.template.sh і src/mon_agent.py.
# Запускати після будь-яких змін у src/ (робить розробник, не на серверах).
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'EOF'
import re
agent = open("src/mon_agent.py", encoding="utf-8").read()
version = re.search(r'^AGENT_VERSION = "([^"]+)"', agent, re.M).group(1)
if "MON_AGENT_PY_EOF" in agent:
    raise SystemExit("agent source must not contain the heredoc marker")
tpl = open("src/install.template.sh", encoding="utf-8").read()
out = tpl.replace("__AGENT_VERSION__", version).replace("__AGENT_PY__", agent.rstrip("\n"))
with open("install.sh", "w", encoding="utf-8", newline="\n") as fh:
    fh.write(out)
print("install.sh built, agent version", version)
EOF
chmod +x install.sh
