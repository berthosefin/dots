import { spawn } from "node:child_process";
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
      lastStopAt.set(session_id, now);
      notify(title, "Task completed");
    };

    const notifyWaiting = (session_id) => {
      const now = Date.now();
      if (now - (lastPermissionAt.get(session_id) ?? 0) < PERMISSION_COOLDOWN_MS) {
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

        // One plugin instance runs per location, but subscribe() delivers
        // the server-wide stream to every instance. Skip events belonging
        // to another location so each turn notifies exactly once.
        const eventDirectory =
          typeof event.location?.directory === "string" ? event.location.directory : "";
        if (cwd && eventDirectory && eventDirectory !== cwd) {
          continue;
        }

        switch (event.type) {
          case "session.execution.succeeded":
          case "session.execution.interrupted":
          case "session.idle":
            notifyStop(session_id);
            break;

          case "session.execution.failed": {
            lastStopAt.set(session_id, Date.now());
            const error = errorMessage(props.error) || "session.execution.failed";
            notify(title, `Task failed: ${truncate(error)}`);
            break;
          }

          case "permission.asked": {
            const now = Date.now();
            if (now - (lastPermissionAt.get(session_id) ?? 0) < PERMISSION_COOLDOWN_MS) {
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
