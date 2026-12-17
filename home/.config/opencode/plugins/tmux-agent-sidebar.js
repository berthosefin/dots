import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";

// Maintained in the dots repo. OpenCode's global plugin dir symlinks here,
// not to the tmux plugin, so hook.sh cannot be found by walking up from this
// file alone. Probe the known TPM install roots first, then fall back to the
// in-repo layout (upstream checkout).
const resolveHookScript = () => {
  const candidates = [];
  const pluginRoots = [
    process.env.TMUX_PLUGIN_MANAGER_PATH,
    join(homedir(), ".config", "tmux", "plugins"),
    join(homedir(), ".tmux", "plugins"),
  ].filter(Boolean);
  for (const root of pluginRoots) {
    candidates.push(join(root, "tmux-agent-sidebar", "hook.sh"));
  }

  let dir = dirname(fileURLToPath(import.meta.url));
  for (let i = 0; i < 4; i += 1) {
    candidates.push(resolve(dir, "hook.sh"));
    const parent = dirname(dir);
    if (parent === dir) {
      break;
    }
    dir = parent;
  }

  for (const candidate of candidates) {
    if (existsSync(candidate)) {
      return candidate;
    }
  }
  return null;
};

const HOOK_COMMAND = (() => {
  const hookScript = resolveHookScript();
  return hookScript
    ? { cmd: "bash", prefix: [hookScript, "opencode"] }
    : { cmd: "tmux-agent-sidebar", prefix: ["hook", "opencode"] };
})();

// Fire-and-forget: OpenCode dispatches hooks without awaiting the returned
// promise, so serializing subprocess exits would only add latency.
const hook = (eventName, payload) => {
  try {
    const child = spawn(HOOK_COMMAND.cmd, [...HOOK_COMMAND.prefix, eventName], {
      stdio: ["pipe", "ignore", "ignore"],
    });
    child.on("error", () => {});
    child.stdin.on("error", () => {});
    child.stdin.end(JSON.stringify(payload));
  } catch {
    // Keep OpenCode running even if the bridge or binary is unavailable.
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

// OpenCode 2 entrypoint: a default definition with an id and setup().
// No @opencode/plugin import is needed; the loader accepts a plain object.
export default {
  id: "tmux-agent-sidebar",

  async setup(ctx) {
    const cwd = typeof ctx.location?.directory === "string" ? ctx.location.directory : "";

    // V1 "chat.message" -> V2 prompt hook (raw prompt text).
    await ctx.session.hook("prompt", (event) => {
      const session_id = pickFirstString(event, ["sessionID", "sessionId", "session_id"]);
      const prompt = typeof event.prompt?.text === "string" ? event.prompt.text : "";
      hook("user-prompt-submit", { cwd, session_id, prompt });
    });

    // V1 "event" hook -> V2 event stream. V2 events carry their payload in
    // `data` (not `properties`), and turn lifecycle uses session.execution.*.
    const controller = new AbortController();
    void (async () => {
      for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
        const props = event.data ?? event.properties ?? {};
        const session_id = pickFirstString(props, ["sessionID", "sessionId", "session_id"]);

        switch (event.type) {
          case "session.created":
            hook("session-start", { cwd, session_id, source: "startup" });
            break;

          case "session.execution.started":
            // Secondary "running" signal; the prompt hook carries the text.
            hook("user-prompt-submit", { cwd, session_id, prompt: "" });
            break;

          case "session.execution.succeeded":
          case "session.execution.interrupted":
            hook("stop", { cwd, session_id, last_message: "" });
            break;

          case "session.execution.failed":
            hook("stop-failure", {
              cwd,
              session_id,
              error: errorMessage(props.error) || "session.execution.failed",
            });
            break;

          // Legacy V2 event names, kept for older daemons.
          case "session.status": {
            const status = props.status?.type ?? props.status;
            if (status === "busy") {
              hook("user-prompt-submit", { cwd, session_id, prompt: "" });
            } else if (status === "idle") {
              hook("stop", { cwd, session_id, last_message: "" });
            } else if (status === "error") {
              hook("stop-failure", {
                cwd,
                session_id,
                error: errorMessage(props.error) || "session.status=error",
              });
            }
            break;
          }

          case "session.idle":
            hook("stop", { cwd, session_id, last_message: "" });
            break;

          case "session.error":
            hook("stop-failure", {
              cwd,
              session_id,
              error: errorMessage(props.error) || "session.error",
            });
            break;

          case "permission.asked":
            hook("notification", { cwd, session_id, wait_reason: "permission_prompt" });
            break;

          // The `question` tool opens a form, not a permission request, so
          // `permission.asked` never fires for it. Notify anyway, otherwise
          // the agent silently waits for an answer the user cannot see.
          case "form.created": {
            const form = props.form ?? {};
            hook("notification", {
              cwd,
              session_id: pickFirstString(form, ["sessionID", "sessionId", "session_id"]),
              wait_reason: "elicitation_dialog",
            });
            break;
          }
        }
      }
    })().catch(() => {});

    // V1 "tool.execute.after" -> V2 tool hook.
    await ctx.tool.hook("execute.after", (event) => {
      const result = event.result ?? {};
      const failure = event.status === "error" ? errorMessage(event.error) : "";
      hook("activity-log", {
        cwd,
        session_id: pickFirstString(event, ["sessionID", "sessionId", "session_id"]),
        tool_name: event.tool ?? "",
        tool_input: event.input ?? {},
        tool_response: {
          title: result.title ?? "",
          output: result.output ?? failure,
          metadata: result.metadata ?? null,
        },
      });
    });

    return () => controller.abort();
  },
};
