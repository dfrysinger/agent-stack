import { execFile, spawn } from "node:child_process";
import { mkdir, readFile, realpath, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";
import { createHash } from "node:crypto";

const exec = promisify(execFile);
const [binary, workspace, name, mailboxCore, helpServer, ...flags] = process.argv.slice(2);
const directory = await realpath(workspace);
const address = `opencode:${name}`;
const lifetime = new AbortController();

async function api(...args) {
  const { stdout } = await exec(binary, ["api", ...args], {
    cwd: directory,
    timeout: 15_000,
    signal: lifetime.signal,
  });
  return JSON.parse(stdout).data;
}

async function configureHelp() {
  const owner = "// Managed by Agent Stack for OpenCode Agent Help\n";
  const configDir = join(directory, ".opencode");
  const file = join(configDir, "opencode.jsonc");
  await mkdir(configDir, { recursive: true });
  const contents = owner + JSON.stringify({
    mcp: { servers: { agent_help: {
      type: "local",
      command: [process.execPath, helpServer],
      protocol: "legacy",
      codemode: false,
      environment: {
        TMUX: process.env.TMUX,
        TMUX_PANE: process.env.TMUX_PANE,
        AGENT_HELP_EXPECTED_SESSION: `opencode-${name}`,
      },
    } } },
  }, null, 2) + "\n";
  try {
    await writeFile(file, contents, { flag: "wx" });
  } catch (error) {
    if (error.code !== "EEXIST") throw error;
    if (!(await readFile(file, "utf8")).startsWith(owner)) {
      throw new Error(`Agent Help could not register: ${file} is user-managed`);
    }
    await writeFile(file, contents);
  }
}

async function attachMailbox(sessionID) {
  const { createConfiguredMailbox } = await import(pathToFileURL(mailboxCore).href);
  const mailbox = createConfiguredMailbox({
    terminalPokeCli: null,
    wakeupAdapters: { opencode: {
      async wake(request) {
        const digest = createHash("sha256")
          .update(`${sessionID}:${request.attemptId}`).digest("hex").slice(0, 24);
        await api("post", `/api/session/${sessionID}/prompt`, "--data", JSON.stringify({
          id: `msg_${digest}`,
          text: `${request.prompt}\nThis Agent Stack session uses ${address}. Load the mailbox skill and pass --name ${address} to check, read, and ack.`,
          delivery: "queue",
          resume: true,
        }));
        return { outcome: "verified" };
      },
    } },
  });
  const options = { targetName: name, signal: lifetime.signal };
  const watchers = [mailbox.watch(address, options)];
  if (mailbox.machineName) {
    watchers.push(mailbox.watch(`${address}@${mailbox.machineName}`, options));
  }
  await Promise.all(watchers);
}

if (helpServer) {
  await configureHelp().catch((error) => console.error(error.message));
}

let target = ["--continue"];
if (mailboxCore) {
  const filter = new URLSearchParams({ directory, parentID: "null", archived: "false", limit: "1" });
  const [latest] = await api("get", `/api/session?${filter}`);
  const session = latest ?? await api("post", "/api/session", "--data", JSON.stringify({
    location: { directory },
  }));
  if (!/^ses[A-Za-z0-9_-]+$/.test(session?.id) || session.location?.directory !== directory) {
    throw new Error("OpenCode did not return a session in the requested workspace");
  }
  target = ["--session", session.id];
  void attachMailbox(session.id).catch((error) => {
    console.error(`OpenCode mailbox watcher failed: ${error.message}`);
  });
}

const tui = spawn(binary, [...target, ...flags, directory], { stdio: "inherit", cwd: directory });
for (const signal of ["SIGHUP", "SIGINT", "SIGTERM"]) {
  process.on(signal, () => {
    lifetime.abort();
    tui.kill(signal);
  });
}
tui.once("error", (error) => {
  lifetime.abort();
  console.error(error.message);
  process.exitCode = 1;
});
tui.once("exit", (code) => {
  lifetime.abort();
  process.exitCode = code ?? 1;
});
