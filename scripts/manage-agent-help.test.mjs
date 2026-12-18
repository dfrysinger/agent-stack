import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import {
  BLOCK_BEGIN,
  BLOCK_END,
  parseCliList,
  reconcile,
  replaceManagedBlock,
} from "./manage-agent-help.mjs";

test("parses and deduplicates supported CLI lists", () => {
  assert.deepEqual(parseCliList("copilot,claude,copilot,codex"), [
    "copilot",
    "claude",
    "codex",
  ]);
  assert.deepEqual(parseCliList("none"), []);
  assert.deepEqual(parseCliList("grok,grok"), ["grok"]);
  assert.deepEqual(parseCliList("agy,agy"), ["agy"]);
  assert.throws(() => parseCliList("copilot,other"));
});

test("adds, replaces, and removes only the managed instruction block", () => {
  const original = "# Existing instructions\n\nKeep this.\n";
  const installed = replaceManagedBlock(original, true);
  assert.match(installed, /# Existing instructions/);
  assert.equal(installed.includes(BLOCK_BEGIN), true);
  const replaced = replaceManagedBlock(installed, true);
  assert.equal(replaced, installed);
  assert.equal(replaceManagedBlock(installed, false), original);
  const spaced = "\n# Existing\n\n\n";
  assert.equal(replaceManagedBlock(replaceManagedBlock(spaced, true), false), "\n# Existing\n");
});

test("refuses malformed or duplicate managed instruction markers", () => {
  assert.throws(() => replaceManagedBlock(`${BLOCK_BEGIN}\ntext\n`, true));
  assert.throws(() => replaceManagedBlock(`${BLOCK_END}\n${BLOCK_BEGIN}\n`, true));
  assert.throws(() =>
    replaceManagedBlock(
      `${BLOCK_BEGIN}\na\n${BLOCK_END}\n${BLOCK_BEGIN}\nb\n${BLOCK_END}\n`,
      true,
    ),
  );
});

test("removes owned entries directly when a previously selected CLI is unavailable", () => {
  const home = mkdtempSync(join(tmpdir(), "agent-help-platforms-"));
  const serverPath = join(home, ".config", "remote-agent-stack", "agent-help", "server", "server.mjs");
  const nodePath = "/opt/homebrew/bin/node-new";
  const installedNodePath = "/opt/homebrew/bin/node-old";
  mkdirSync(join(home, ".copilot"), { recursive: true });
  mkdirSync(join(home, ".claude"), { recursive: true });
  mkdirSync(join(home, ".codex"), { recursive: true });
  mkdirSync(join(home, ".grok", "rules"), { recursive: true });
  writeFileSync(
    join(home, ".copilot", "mcp-config.json"),
    JSON.stringify({
      mcpServers: {
        "agent-help": { command: installedNodePath, args: [serverPath] },
        keep: { command: "keep", args: [] },
      },
    }),
  );
  writeFileSync(
    join(home, ".claude.json"),
    JSON.stringify({
      mcpServers: {
        "agent-help": { command: installedNodePath, args: [serverPath] },
        keep: { command: "keep", args: [] },
      },
    }),
  );
  writeFileSync(
    join(home, ".codex", "config.toml"),
    `model = "test"\n\n[mcp_servers.agent-help]\n    command = "${installedNodePath}"\nargs = ["${serverPath}"]\n\n[mcp_servers.keep]\ncommand = "keep"\nargs = []\n`,
  );
  writeFileSync(
    join(home, ".grok", "config.toml"),
    `model = "test"\n\n[mcp_servers.agent-help]\ncommand = "${installedNodePath}"\nargs = ["${serverPath}"]\n\n[mcp_servers.keep]\ncommand = "keep"\nargs = []\n`,
  );
  for (const path of [
    join(home, ".copilot", "copilot-instructions.md"),
    join(home, ".claude", "CLAUDE.md"),
    join(home, ".codex", "AGENTS.md"),
    join(home, ".grok", "rules", "agent-help.md"),
  ]) {
    writeFileSync(path, replaceManagedBlock("# Keep\n", true));
  }

  const originalPath = process.env.PATH;
  process.env.PATH = join(home, "empty-bin");
  try {
    reconcile({ selected: [], nodePath, serverPath, home });
  } finally {
    process.env.PATH = originalPath;
  }

  assert.equal(
    JSON.parse(readFileSync(join(home, ".copilot", "mcp-config.json"))).mcpServers[
      "agent-help"
    ],
    undefined,
  );
  assert.equal(
    JSON.parse(readFileSync(join(home, ".claude.json"))).mcpServers["agent-help"],
    undefined,
  );
  assert.doesNotMatch(
    readFileSync(join(home, ".codex", "config.toml"), "utf8"),
    /mcp_servers\.agent-help/,
  );
  assert.match(
    readFileSync(join(home, ".codex", "config.toml"), "utf8"),
    /mcp_servers\.keep/,
  );
  assert.doesNotMatch(
    readFileSync(join(home, ".grok", "config.toml"), "utf8"),
    /mcp_servers\.agent-help/,
  );
  assert.match(
    readFileSync(join(home, ".grok", "config.toml"), "utf8"),
    /mcp_servers\.keep/,
  );
  assert.equal(
    readFileSync(join(home, ".grok", "rules", "agent-help.md"), "utf8").includes(
      BLOCK_BEGIN,
    ),
    false,
  );
});

test("keeps instruction files free of the managed block while registering the tool", () => {
  const home = mkdtempSync(join(tmpdir(), "agent-help-instructions-"));
  const bin = join(home, "bin");
  const serverPath = join(home, "server.mjs");
  mkdirSync(bin, { recursive: true });
  mkdirSync(join(home, ".copilot"), { recursive: true });
  const stub = join(bin, "copilot");
  writeFileSync(stub, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  chmodSync(stub, 0o755);

  const instructions = join(home, ".copilot", "copilot-instructions.md");
  writeFileSync(instructions, replaceManagedBlock("# Keep\n", true));
  assert.equal(readFileSync(instructions, "utf8").includes(BLOCK_BEGIN), true);

  const originalPath = process.env.PATH;
  process.env.PATH = `${bin}:${originalPath}`;
  try {
    reconcile({ selected: ["copilot"], nodePath: process.execPath, serverPath, home });
  } finally {
    process.env.PATH = originalPath;
  }

  const after = readFileSync(instructions, "utf8");
  assert.equal(after.includes(BLOCK_BEGIN), false, "managed block must be stripped");
  assert.equal(after.includes(BLOCK_END), false);
  assert.match(after, /# Keep/, "unmanaged content must survive");
});

test("registers and removes Grok agent-help through the CLI", () => {
  const home = mkdtempSync(join(tmpdir(), "agent-help-grok-"));
  const bin = join(home, "bin");
  const serverPath = join(home, "server.mjs");
  const nodePath = "/opt/homebrew/bin/node";
  const statePath = join(home, "mcp.json");
  mkdirSync(bin, { recursive: true });
  writeFileSync(
    join(bin, "grok"),
    `#!/bin/sh
state=${JSON.stringify(statePath)}
if [ "$1" = "--version" ]; then exit 0; fi
if [ "$1" = "mcp" ] && [ "$2" = "list" ]; then
  if [ -f "$state" ]; then cat "$state"; else printf '[]\\n'; fi
  exit 0
fi
if [ "$1" = "mcp" ] && [ "$2" = "add" ]; then
  node -e 'const fs=require("fs"); const [state,name,command,server]=process.argv.slice(1); fs.writeFileSync(state, JSON.stringify([{name,command,args:[server],enabled:true,scope:"user"}])+"\\n");' "$state" "$3" "$5" "$6"
  exit 0
fi
if [ "$1" = "mcp" ] && [ "$2" = "remove" ]; then
  rm -f "$state"
  exit 0
fi
echo "unexpected $*" >&2
exit 1
`,
    { mode: 0o755 },
  );
  chmodSync(join(bin, "grok"), 0o755);

  const originalPath = process.env.PATH;
  process.env.PATH = `${bin}:${originalPath}`;
  try {
    reconcile({ selected: ["grok"], nodePath, serverPath, home });
    const listed = JSON.parse(readFileSync(statePath, "utf8"));
    assert.equal(listed[0].command, nodePath);
    assert.deepEqual(listed[0].args, [serverPath]);
    reconcile({ selected: [], nodePath, serverPath, home });
    assert.equal(existsSync(statePath), false);
  } finally {
    process.env.PATH = originalPath;
  }
});

test("refuses a foreign Grok agent-help entry", () => {
  const home = mkdtempSync(join(tmpdir(), "agent-help-grok-foreign-"));
  const bin = join(home, "bin");
  const serverPath = join(home, "server.mjs");
  const statePath = join(home, "mcp.json");
  mkdirSync(bin, { recursive: true });
  writeFileSync(
    statePath,
    `${JSON.stringify([{ name: "agent-help", command: "node", args: ["/other/server.mjs"] }])}\n`,
  );
  writeFileSync(
    join(bin, "grok"),
    `#!/bin/sh
if [ "$1" = "--version" ]; then exit 0; fi
if [ "$1" = "mcp" ] && [ "$2" = "list" ]; then
  cat ${JSON.stringify(statePath)}
  exit 0
fi
echo "unexpected $*" >&2
exit 1
`,
    { mode: 0o755 },
  );
  chmodSync(join(bin, "grok"), 0o755);

  const originalPath = process.env.PATH;
  process.env.PATH = bin;
  try {
    assert.throws(() =>
      reconcile({
        selected: ["grok"],
        nodePath: process.execPath,
        serverPath,
        home,
      }),
    );
    assert.match(readFileSync(statePath, "utf8"), /\/other\/server\.mjs/);
  } finally {
    process.env.PATH = originalPath;
  }
});

test("registers, removes, and refuses foreign Antigravity CLI (agy) agent-help entries", () => {
  const home = mkdtempSync(join(tmpdir(), "agent-help-agy-"));
  const bin = join(home, "bin");
  const serverPath = join(home, "server.mjs");
  const nodePath = "/opt/homebrew/bin/node";
  const configPath = join(home, ".gemini", "config", "mcp_config.json");
  mkdirSync(bin, { recursive: true });
  writeFileSync(
    join(bin, "agy"),
    `#!/bin/sh
config=${JSON.stringify(configPath)}
if [ "$1" = "--version" ]; then exit 0; fi
if [ "$1" = "mcp" ] && [ "$2" = "add" ]; then
  node -e 'const fs=require("fs"), path=require("path"); const [cfg,name,cmd,srv]=process.argv.slice(1); fs.mkdirSync(path.dirname(cfg),{recursive:true}); const data=fs.existsSync(cfg)?JSON.parse(fs.readFileSync(cfg,"utf8")):{}; data.mcpServers=data.mcpServers||{}; data.mcpServers[name]={command:cmd,args:[srv],disabled:false}; fs.writeFileSync(cfg, JSON.stringify(data,null,2)+"\\n");' "$config" "$3" "$5" "$6"
  exit 0
fi
if [ "$1" = "mcp" ] && [ "$2" = "remove" ]; then
  node -e 'const fs=require("fs"); const [cfg,name]=process.argv.slice(1); if(!fs.existsSync(cfg)) process.exit(0); const data=JSON.parse(fs.readFileSync(cfg,"utf8")); if(data.mcpServers) delete data.mcpServers[name]; fs.writeFileSync(cfg, JSON.stringify(data,null,2)+"\\n");' "$config" "$3"
  exit 0
fi
echo "unexpected $*" >&2
exit 1
`,
    { mode: 0o755 },
  );
  chmodSync(join(bin, "agy"), 0o755);

  const originalPath = process.env.PATH;
  process.env.PATH = `${bin}:${originalPath}`;
  try {
    reconcile({ selected: ["agy"], nodePath, serverPath, home });
    const installed = JSON.parse(readFileSync(configPath, "utf8"));
    assert.equal(installed.mcpServers["agent-help"].command, nodePath);
    assert.deepEqual(installed.mcpServers["agent-help"].args, [serverPath]);

    reconcile({ selected: [], nodePath, serverPath, home });
    const removed = JSON.parse(readFileSync(configPath, "utf8"));
    assert.equal(removed.mcpServers["agent-help"], undefined);

    // Foreign entry refusal
    writeFileSync(
      configPath,
      JSON.stringify({
        mcpServers: {
          "agent-help": { command: "node", args: ["/other/server.mjs"] },
        },
      }),
    );
    assert.throws(() =>
      reconcile({ selected: ["agy"], nodePath, serverPath, home }),
    );
    assert.match(readFileSync(configPath, "utf8"), /\/other\/server\.mjs/);
  } finally {
    process.env.PATH = originalPath;
  }
});
