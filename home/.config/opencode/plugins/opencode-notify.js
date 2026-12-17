import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { basename } from "node:path";

// opencode-notify: desktop notifications for OpenCode turn lifecycle.
// Deliberately tmux-free: no pane options, no hook.sh, no Rust binary.
// Runs in the OpenCode server process and spawns notify-send directly,
// so it works from any terminal in the graphical session.

const notify = (title, body) => {
  try {
    const child = spawn(
      "notify-send",
      ["--app-name=opencode-notify", "--urgency=normal", title, body],
      { stdio: "ignore" },
    );
    child.on("error", () => {});
  } catch {
    // Keep OpenCode running even if notify-send is unavailable.
  }
};

const pickFirstString = (value, keys) => {
  for (const key of keys) {
    const candidate = value?.[key];
    if (typeof candidate === "string" && candidate) {
      return candidate;
    }
  }
  return "";
};

const errorMessage = (err) => {
  if (!err) return "";
  if (typeof err === "string") return err;
  if (typeof err === "object") {
    return pickFirstString(err, ["message", "name"]) || JSON.stringify(err);
  }
  return String(err);
};

const truncate = (text, max = 240) => {
  const trimmed = text.trim();
  return trimmed.length <= max ? trimmed : `${trimmed.slice(0, max)}…`;
};

// One plugin instance runs per location inside the same server process,
// and neither the tool hook nor session.idle can be reliably filtered by
// location. Cross-instance dedup therefore goes through a shared stamp
// file: claim-or-skip is synchronous, so the second instance's handler
// (a later tick in the same process) always sees the first one's stamp.
const STAMP_FILE = "/tmp/opencode/opencode-notify-stamps.json";

const claimStamp = (key, windowMs) => {
  try {
    mkdirSync("/tmp/opencode", { recursive: true });
    let stamps = {};
    try {
      stamps = JSON.parse(readFileSync(STAMP_FILE, "utf8"));
    } catch {}
    const now = Date.now();
    if (now - (stamps[key] ?? 0) < windowMs) {
      return false;
    }
    stamps[key] = now;
    for (const k of Object.keys(stamps)) {
      if (now - stamps[k] > 120_000) {
        delete stamps[k];
      }
    }
    writeFileSync(STAMP_FILE, JSON.stringify(stamps));
    return true;
  } catch {
    return true;
  }
};

const STOP_DEDUP_MS = 5_000;
const PERMISSION_COOLDOWN_MS = 120_000;

export default {
  id: "opencode-notify",

  async setup(ctx) {
    const cwd = typeof ctx.location?.directory === "string" ? ctx.location.directory : "";
    const repo = cwd ? basename(cwd) : "opencode";
    const title = `${repo} / opencode`;

    const lastStopAt = new Map();
    const lastPermissionAt = new Map();

    const notifyStop = (session_id) => {
      const now = Date.now();
      if (now - (lastStopAt.get(session_id) ?? 0) < STOP_DEDUP_MS) {
        return;
      }
      if (!claimStamp(`${session_id}:stop`, 10_000)) {
        return;
      }
      lastStopAt.set(session_id, now);
      notify(title, "Task completed");
    };

    const notifyWaiting = (session_id) => {
      const now = Date.now();
      if (now - (lastPermissionAt.get(session_id) ?? 0) < PERMISSION_COOLDOWN_MS) {
        return;
      }
      if (!claimStamp(`${session_id}:wait`, PERMISSION_COOLDOWN_MS)) {
        return;
      }
      lastPermissionAt.set(session_id, now);
      notify(title, "Waiting for your answer");
    };

    const controller = new AbortController();
    void (async () => {
      for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
        const props = event.data ?? event.properties ?? {};
        const session_id = pickFirstString(props, ["sessionID", "sessionId", "session_id"]);

        // Skip events belonging to another location when the envelope
        // carries one. session.idle is intentionally not used as a stop
        // signal: it arrives without a usable location through the SDK,
        // which let the fondro instance notify for dots turns.
        const eventDirectory =
          typeof event.location?.directory === "string" ? event.location.directory : "";
        if (cwd && eventDirectory && eventDirectory !== cwd) {
          continue;
        }

        switch (event.type) {
          case "session.execution.succeeded":
          case "session.execution.interrupted":
            notifyStop(session_id);
            break;

          case "session.execution.failed": {
            lastStopAt.set(session_id, Date.now());
            if (!claimStamp(`${session_id}:failed`, 10_000)) {
              break;
            }
            const error = errorMessage(props.error) || "session.execution.failed";
            notify(title, `Task failed: ${truncate(error)}`);
            break;
          }

          case "permission.asked": {
            const now = Date.now();
            if (now - (lastPermissionAt.get(session_id) ?? 0) < PERMISSION_COOLDOWN_MS) {
              break;
            }
            if (!claimStamp(`${session_id}:permission`, PERMISSION_COOLDOWN_MS)) {
              break;
            }
            lastPermissionAt.set(session_id, now);
            notify(title, "Permission required");
            break;
          }

          case "form.created": {
            const form = props.form ?? {};
            const formSession =
              pickFirstString(form, ["sessionID", "sessionId", "session_id"]) || session_id;
            notifyWaiting(formSession);
            break;
          }
        }
      }
    })().catch(() => {});

    // The harness `question` tool emits no server event (no form.created,
    // no permission.asked), but it does pass through the tool hook, so
    // notify from execute.before: the moment the agent starts waiting
    // for the user's answer.
    try {
      await ctx.tool.hook("execute.before", (event) => {
        if (typeof event.tool === "string" && event.tool.toLowerCase() === "question") {
          notifyWaiting(pickFirstString(event, ["sessionID", "sessionId", "session_id"]));
        }
      });
    } catch {
      // Daemons without execute.before: form.created above is the fallback.
    }

    return () => controller.abort();
  },
};
