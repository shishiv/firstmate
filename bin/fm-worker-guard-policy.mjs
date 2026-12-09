#!/usr/bin/env node
// Decision owner for the worker guard: whether one tool call of a ship or scout
// worker may run. A worker runs as the same Unix user as its supervisor, with
// every tool trusted, so these two rules are enforced here and not left to
// instructions:
//   - Credential files. A worker may not name one of its home's credential
//     files in a tool call, so it cannot read, source, copy, change, create, or
//     delete one. When a task needs one, the worker stops with a `blocked:` line
//     and firstmate runs that step.
//   - Broad kills. A worker may not kill processes by name, pattern, or port, or
//     signal a whole process group or every process it owns. A Kiro worker's
//     command line carries its whole brief, so a pattern can match the other
//     workers too. A worker stops only a pid it saved itself.
// bin/fm-worker-guard-pretool-check.sh is the transport: it adds the homes
// related to each one, runs this policy on a PreToolUse payload, and renders
// the deny.
// bin/fm-kiro-turnend-hook.sh runs it for every tool call of a Kiro ship or
// scout and of their sub-agent sessions; supervisor sessions (the primary and
// second mates) never reach it.
//
// Credential files of a home <root> (one per --home):
//   - <root>/.env;
//   - any file under <root>/config/ whose name looks like a credential
//     (CREDENTIAL_NAMES), whether or not it exists yet;
//   - any path matching a line of <root>/config/worker-protected-files: one
//     glob per line (`*`, `?`, `[...]`), absolute or relative to <root>, with
//     `#` comments. The list only adds files.
//
// A tool call names a credential file when:
//   - a string anywhere in its input, taken whole as a path (absolute, `~`,
//     `$HOME`, `file://`, or relative to the tool's cwd), lands on one once
//     symlinks resolve;
//   - a `command` string in its input, read by the shared shell lexer
//     (bin/fm-arm-command-policy.mjs), has a word that does. Every word and
//     redirection target counts, including those inside substitutions, groups,
//     `bash -c` and `eval` payloads, and here-documents fed to a shell; so do
//     the part after `=` or `@` and each `:`-separated part. Variables assigned
//     literally in the command are substituted, relative words resolve against
//     the cwd and every `cd` target in the command, and unquoted globs and
//     braces match against the credential files that exist;
//   - a recursive reader (grep -r, rg, ag, ack, ugrep, find with -exec or
//     xargs, cp -r or -a, scp -r, rsync) names <root> or a directory under
//     <root>/config that holds one.
// Only a whole word or string is a path, so a sentence that mentions one (a
// commit message, the `blocked:` line the refusal asks for) is allowed.
// list_directory and file_search are never refused: file names are not secrets.
//
// Broad kills refused: pkill, killall, killall5, skill, fuser -k; kill with -1,
// 0, or another negative pid; and kill or `xargs kill` in a command that also
// looks pids up by name, pattern, or port (pgrep, pidof, lsof, or ps piped on).
// A kill of a pid written out or held in a variable is allowed.
//
// A command the lexer cannot read, or input that makes this policy fail, is
// judged on its raw text instead: it is refused when it mentions a path inside
// a home's config/ or a home's .env, or names pkill, killall, killall5, or
// skill, or kill beside pgrep, pidof, or lsof.
//
// This judges what a tool call says, not what it does. Not covered: a path
// built at runtime (`$(printf ...)`, base64), a path inside program text
// (`python -c "open('...')"`), a script that opens the file itself, a recursive
// search rooted above <root>, a remote command, and a worker that edits its own
// hook file, task record, or this code.
//
// Usage:
//   <PreToolUse JSON on stdin> | node fm-worker-guard-policy.mjs --home <root>...
//   node fm-worker-guard-policy.mjs --home <root>... --command '<cmd>' [--cwd <dir>]
// Prints `allow`, or `deny<TAB><code><TAB><reason>`, and exits 0; a usage error
// exits 2. It reads the tool call as text and never runs or sources any part
// of it.

import path from "node:path";
import fs from "node:fs";
import { fileURLToPath } from "node:url";
import {
  Lexer,
  splitProgram,
  commandPosition,
  shellInvocation,
  evalPayload,
  shellHeredocPayloads,
  shellHereStringPayloads,
} from "./fm-arm-command-policy.mjs";

const CREDENTIAL_NAMES = [
  /\.env$/i,
  /token/i,
  /secret/i,
  /passw(?:or)?d/i,
  /credential/i,
  /oauth/i,
  /api[-_]?key/i,
  /\.(?:key|pem|p12|pfx)$/i,
  /^id_(?:rsa|dsa|ecdsa|ed25519)/i,
  /^auth\.json$/i,
];
const EXTRA_LIST = "worker-protected-files";
const NAMES_ONLY_TOOLS = new Set(["list_directory", "file_search"]);
const RESERVED_WORDS = new Set(["!", "if", "then", "else", "elif", "while", "until", "do", "time"]);
const NAME_KILLERS = new Set(["pkill", "killall", "killall5", "skill"]);
const PID_LOOKUPS = new Set(["pgrep", "pidof", "lsof"]);
const EXEC_WRAPPERS = new Set(["nice", "ionice", "stdbuf", "chrt", "taskset", "setsid", "unbuffer", "watch", "strace", "ltrace"]);
const GREP_FAMILY = new Set(["grep", "egrep", "fgrep", "zgrep"]);
const ALWAYS_RECURSIVE = new Set(["rg", "ag", "ack", "ugrep", "rsync"]);
const FIND_RUNNERS = new Set(["-exec", "-execdir", "-ok", "-okdir"]);
const MAX_DEPTH = 8;
const MAX_STRING = 8192;
const MAX_STRINGS = 4000;
const HOME = process.env.HOME || "";

const STOP_ONLY_YOUR_OWN =
  "Stop only a process you started yourself, by the pid you saved when you started it (`$!`) or wrote to your own pidfile, or bound a command with `timeout <seconds> <command>`.";

function base(value) {
  return value.split("/").filter(Boolean).at(-1) || value;
}

function isInside(target, dir) {
  return target.startsWith(dir.endsWith("/") ? dir : `${dir}/`);
}

// The real path of <target>, resolving its longest existing prefix, so a path
// whose leaf does not exist yet still resolves through symlinked parents.
function realOf(target) {
  let head = target;
  const rest = [];
  for (;;) {
    try {
      return path.join(fs.realpathSync(head), ...rest);
    } catch {}
    const parent = path.dirname(head);
    if (parent === head) return target;
    rest.unshift(path.basename(head));
    head = parent;
  }
}

function forms(target) {
  const normal = path.normalize(target);
  return [...new Set([normal, realOf(normal)])];
}

function isDirectory(target) {
  try {
    return fs.statSync(target).isDirectory();
  } catch {
    return false;
  }
}

function escapeRegExp(text) {
  return text.replace(/[\\^$.|+()[\]{}]/g, "\\$&");
}

// A shell glob over a whole path as an anchored RegExp: `*` and `?` stay inside
// one path segment, `[...]` is a class, and `{a,b}` is brace alternation.
function globRegExp(glob) {
  let out = "";
  let depth = 0;
  for (let i = 0; i < glob.length; i += 1) {
    const char = glob[i];
    if (char === "*") {
      while (glob[i + 1] === "*") i += 1;
      out += "[^/]*";
    } else if (char === "?") {
      out += "[^/]";
    } else if (char === "[") {
      const end = glob.indexOf("]", i + 2);
      if (end === -1) {
        out += "\\[";
        continue;
      }
      let body = glob.slice(i + 1, end);
      if (body[0] === "!" || body[0] === "^") body = `^${body.slice(1)}`;
      out += `[${body.replace(/\\/g, "\\\\")}]`;
      i = end;
    } else if (char === "{") {
      depth += 1;
      out += "(?:";
    } else if (char === "}" && depth > 0) {
      depth -= 1;
      out += ")";
    } else if (char === "," && depth > 0) {
      out += "|";
    } else {
      out += escapeRegExp(char);
    }
  }
  if (depth > 0) return null;
  try {
    return new RegExp(`^${out}$`);
  } catch {
    return null;
  }
}

function credentialName(name) {
  return CREDENTIAL_NAMES.some((pattern) => pattern.test(name));
}

function readExtras(root, config) {
  let text;
  try {
    text = fs.readFileSync(path.join(config, EXTRA_LIST), "utf8");
  } catch {
    return [];
  }
  const extras = [];
  for (const line of text.split("\n")) {
    const entry = line.trim();
    if (!entry || entry.startsWith("#")) continue;
    const glob = path.normalize(path.isAbsolute(entry) ? entry : path.join(root, entry));
    const pattern = globRegExp(glob);
    if (pattern) extras.push({ glob, pattern });
  }
  return extras;
}

function loadHomes(roots) {
  const homes = [];
  for (const given of roots) {
    const named = path.normalize(path.resolve(given));
    const root = realOf(named);
    if (homes.some((home) => home.root === root)) continue;
    const config = path.join(root, "config");
    homes.push({
      root,
      config,
      env: path.join(root, ".env"),
      names: [...new Set([named, root])],
      extras: readExtras(root, config),
    });
  }
  return homes;
}

// The credential file <target> lands on, or "". An existing directory is never
// one; the recursive-reader check below owns directories.
function credentialAt(target, homes) {
  for (const form of forms(target)) {
    for (const home of homes) {
      const hit =
        form === home.env ||
        (isInside(form, home.config) && credentialName(path.basename(form))) ||
        home.extras.some((extra) => extra.pattern.test(form));
      if (hit && !isDirectory(form)) return form;
    }
  }
  return "";
}

// Every credential file that exists now, for glob words and recursive readers.
// A listed glob is walked from its last fixed folder, only as deep as it reaches.
function existingCredentials(homes) {
  const found = new Set();
  const walk = (dir, depth, maxDepth, keep) => {
    if (depth > maxDepth) return;
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full, depth + 1, maxDepth, keep);
      else if (keep(full)) found.add(full);
    }
  };
  for (const home of homes) {
    if (fs.existsSync(home.env)) found.add(home.env);
    walk(home.config, 0, 6, (file) => credentialAt(file, homes));
    for (const extra of home.extras) {
      const cut = extra.glob.search(/[*?[{]/);
      const fixed = path.dirname(cut === -1 ? extra.glob : extra.glob.slice(0, cut + 1));
      const reach = extra.glob.slice(fixed.length + 1).split("/").length - 1;
      walk(fixed, 0, reach, (file) => extra.pattern.test(file));
    }
  }
  return [...found];
}

function expandWord(value, vars) {
  let text = value;
  if (text.startsWith("file://")) text = text.slice("file://".length);
  if (HOME && (text === "~" || text.startsWith("~/"))) text = HOME + text.slice(1);
  return text.replace(/\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)/g, (match, braced, bare) => {
    const name = braced || bare;
    if (vars.has(name)) return vars.get(name);
    if (name === "HOME" && HOME) return HOME;
    return match;
  });
}

// The absolute paths a word could name. A word that still holds a variable
// names nothing this policy can know.
function candidatePaths(value, bases) {
  if (!value || value.length > MAX_STRING || /[\n\0$]/.test(value)) return [];
  if (path.isAbsolute(value)) return [path.normalize(value)];
  return bases.map((dir) => path.resolve(dir, value));
}

function wordPieces(value) {
  const pieces = new Set([value]);
  const equals = value.indexOf("=");
  if (equals !== -1) pieces.add(value.slice(equals + 1));
  const at = value.lastIndexOf("@");
  if (at !== -1) pieces.add(value.slice(at + 1));
  for (const piece of [...pieces]) {
    if (!piece.includes(":")) continue;
    for (const part of piece.split(":")) if (part) pieces.add(part);
  }
  return [...pieces];
}

function pathHit(value, ctx) {
  for (const target of candidatePaths(value, ctx.bases)) {
    const hit = credentialAt(target, ctx.homes);
    if (hit) return hit;
  }
  return "";
}

function globHit(value, ctx) {
  for (const target of candidatePaths(value, ctx.bases)) {
    const pattern = globRegExp(target);
    if (!pattern) continue;
    const hit = ctx.credentials().find((file) => pattern.test(file) || pattern.test(realOf(file)));
    if (hit) return hit;
  }
  return "";
}

function denied(code, reason) {
  return { deny: { code, reason }, kill: false, lookup: false };
}

function credentialReason(file) {
  return `[worker-guard] Firstmate refused this tool call because it names ${file}, a Firstmate credential file, which a worker may not read, use, copy, or change. Do not look for another way to reach it. If your task needs something from that file, append a \`blocked:\` line naming the file and the step to your status file, with the status command from your instructions, and stop; firstmate does that step itself.`;
}

function directoryReason({ dir, example }) {
  return `[worker-guard] Firstmate refused this command because it reads every file under ${dir}, which holds Firstmate credential files (such as ${example}). Search or copy only the files or folders you need, outside that config folder. If your task needs a credential, append a \`blocked:\` line naming it and the step to your status file and stop; firstmate does that step itself.`;
}

function broadKillReason(form) {
  return `[worker-guard] Firstmate refused this command because it kills processes by name, pattern, or port (${form}), which can also stop other workers and firstmate: their command lines can match the same name or pattern. ${STOP_ONLY_YOUR_OWN}`;
}

function groupKillReason(target) {
  return `[worker-guard] Firstmate refused this command because \`kill ${target}\` signals ${target === "-1" ? "every process you own" : "a whole process group"}, which can stop other workers and firstmate itself. ${STOP_ONLY_YOUR_OWN}`;
}

function lookupKillReason(lookup) {
  return `[worker-guard] Firstmate refused this command because it looks processes up by name, pattern, or port (${lookup}) and kills what it finds, which also stops other workers whose command lines match. ${STOP_ONLY_YOUR_OWN}`;
}

function unreadableReason(home) {
  return `[worker-guard] Firstmate refused this command because it could not be parsed and it mentions ${home.config} or ${home.env}, where Firstmate keeps credential files. Rewrite it in a plainer form that does not touch them.`;
}

function stripReserved(tokens) {
  let index = 0;
  while (index < tokens.length && tokens[index].type === "word" && !tokens[index].quoted && RESERVED_WORDS.has(tokens[index].value)) {
    index += 1;
  }
  return index === 0 ? tokens : tokens.slice(index);
}

// The command a wrapper such as `nice -n 10` runs, so its kill is seen.
function wrappedCommandPosition(position) {
  if (!position.command || !EXEC_WRAPPERS.has(base(position.command.value))) return position;
  for (let index = position.index + 1; index < position.words.length; index += 1) {
    const value = position.words[index].value;
    if (value.startsWith("-") || /^\d+$/.test(value)) continue;
    return { ...position, index, command: position.words[index] };
  }
  return position;
}

// Literal assignments and `cd` targets bind every word of the same command:
// the policy reads a command whole rather than in execution order.
function learnBindings(position, ctx) {
  for (const word of position.words) {
    const match = word.value.match(/^([A-Za-z_][A-Za-z0-9_]*)=([\s\S]*)$/);
    if (match && word.subs.length === 0) ctx.vars.set(match[1], expandWord(match[2], ctx.vars));
  }
  const name = base(position.command?.value || "");
  if (name !== "cd" && name !== "pushd") return;
  const target = position.words.slice(position.index + 1).find((word) => !word.value.startsWith("-"));
  if (!target || target.subs.length > 0) return;
  for (const dir of candidatePaths(expandWord(target.value, ctx.vars), ctx.bases)) {
    if (!ctx.bases.includes(dir)) ctx.bases.push(dir);
  }
}

function nestedPrograms(tokens, position, ctx) {
  const programs = [];
  for (const token of tokens) {
    if (token.type === "group") programs.push(token.content);
    if (token.type === "word") for (const substitution of token.subs) programs.push(substitution.content);
  }
  programs.push(...position.wrapperPayloads);
  const shell = shellInvocation(position);
  if (shell?.kind === "command" && shell.payload) programs.push(expandWord(shell.payload.value, ctx.vars));
  if (base(position.command?.value || "") === "eval") {
    programs.push(evalPayload(position) ?? position.words.slice(position.index + 1).map((word) => expandWord(word.value, ctx.vars)).join(" "));
  }
  programs.push(...shellHeredocPayloads(tokens, position), ...shellHereStringPayloads(tokens, position));
  return programs;
}

function credentialWord(tokens, ctx) {
  for (const token of tokens) {
    if (token.type !== "word") continue;
    for (const piece of wordPieces(expandWord(token.value, ctx.vars))) {
      const hit = token.unquotedExpansion && /[*?[{]/.test(piece) ? globHit(piece, ctx) : pathHit(piece, ctx);
      if (hit) return hit;
    }
  }
  return "";
}

function readsRecursively(name, args, nodes) {
  if (ALWAYS_RECURSIVE.has(name)) return true;
  if (GREP_FAMILY.has(name)) {
    return args.some(
      (arg, index) =>
        arg === "--recursive" ||
        arg === "--dereference-recursive" ||
        arg === "--directories=recurse" ||
        /^-[A-Za-z]*[rR]/.test(arg) ||
        (arg === "-d" && args[index + 1] === "recurse"),
    );
  }
  if (name === "cp") return args.some((arg) => arg === "--recursive" || arg === "--archive" || /^-[A-Za-z]*[rRa]/.test(arg));
  if (name === "scp") return args.some((arg) => /^-[A-Za-z]*r/.test(arg));
  if (name === "find") {
    return args.some((arg) => FIND_RUNNERS.has(arg)) || nodes.some((node) => base(node.position.command?.value || "") === "xargs");
  }
  return false;
}

// The protected directory a recursive reader of <target> would read through:
// a home's root or a directory under its config/ that holds a credential file.
function protectedDirectory(target, ctx) {
  for (const form of forms(target)) {
    for (const home of ctx.homes) {
      if (form !== home.root && form !== home.config && !isInside(form, home.config)) continue;
      const example = ctx.credentials().find((file) => file === form || isInside(file, form));
      if (example) return { dir: form, example };
    }
  }
  return null;
}

function recursiveRoot(name, position, nodes, ctx) {
  const words = position.words.slice(position.index + 1);
  if (!readsRecursively(name, words.map((word) => word.value), nodes)) return null;
  for (const word of words) {
    if (word.value.startsWith("-") || word.subs.length > 0) continue;
    for (const target of candidatePaths(expandWord(word.value, ctx.vars), ctx.bases)) {
      const found = protectedDirectory(target, ctx);
      if (found) return found;
    }
  }
  return null;
}

// The pid operand of `kill` that reaches more than one process: -1 (every
// process the user owns), 0 (the caller's process group), or another negative
// pid (a whole process group).
function groupTarget(values) {
  let index = 0;
  if (["-s", "-n", "--signal"].includes(values[0])) index = 2;
  else if (["-l", "-L", "--list", "--table"].includes(values[0])) return "";
  else if (values[0] && values[0] !== "--" && /^-./.test(values[0])) index = 1;
  if (values[index] === "--") index += 1;
  return values.slice(index).find((value) => value === "0" || /^-\d+$/.test(value)) || "";
}

function killVerdict(name, position, separators, index) {
  const values = position.words.slice(position.index + 1).map((word) => word.value);
  if (NAME_KILLERS.has(name)) return denied("broad-kill", broadKillReason(name));
  if (name === "fuser" && values.some((value) => value === "--kill" || /^-[A-Za-z]*k/.test(value))) {
    return denied("broad-kill", broadKillReason("fuser -k"));
  }
  if (name === "xargs") {
    const killer = values.find((value) => NAME_KILLERS.has(base(value)));
    if (killer) return denied("broad-kill", broadKillReason(`xargs ${base(killer)}`));
    return { deny: null, kill: values.some((value) => base(value) === "kill"), lookup: false };
  }
  if (name === "kill") {
    const target = groupTarget(values);
    if (target) return denied("broad-kill", groupKillReason(target));
    return { deny: null, kill: true, lookup: false };
  }
  const piped = separators[index] === "|" || separators[index] === "|&";
  return { deny: null, kill: false, lookup: PID_LOOKUPS.has(name) || (name === "ps" && piped) ? name : false };
}

function rawVerdict(command, ctx) {
  const text = HOME ? command.replace(/\$\{HOME\}|\$HOME\b/g, HOME).replace(/(^|[\s'"=:(])~(?=\/)/g, `$1${HOME}`) : command;
  for (const home of ctx.homes) {
    for (const name of home.names) {
      if (text.includes(`${path.join(name, "config")}/`) || text.includes(path.join(name, ".env"))) {
        return denied("unreadable-command", unreadableReason(home));
      }
    }
  }
  const word = (pattern) => new RegExp(`(?:^|[^\\w-])(?:${pattern})(?:[^\\w-]|$)`).test(text);
  if (word("pkill|killall5?|skill")) return denied("broad-kill", broadKillReason("a kill by name in a command that could not be parsed"));
  if (word("kill") && word("pgrep|pidof|lsof")) return denied("broad-kill", lookupKillReason("a pid lookup in a command that could not be parsed"));
  return { deny: null, kill: false, lookup: false };
}

function analyzeShell(command, ctx, depth = 0) {
  if (depth > MAX_DEPTH) return rawVerdict(command, ctx);
  const lexed = new Lexer(command).tokenize();
  if (lexed.error) return rawVerdict(command, ctx);
  const program = splitProgram(lexed.tokens);
  const local = { ...ctx, bases: [...ctx.bases], vars: new Map(ctx.vars) };
  const nodes = program.nodes.map((raw) => {
    const tokens = stripReserved(raw);
    return { tokens, position: wrappedCommandPosition(commandPosition(tokens)) };
  });
  for (const node of nodes) learnBindings(node.position, local);
  const result = { deny: null, kill: false, lookup: false };
  for (let index = 0; index < nodes.length; index += 1) {
    const { tokens, position } = nodes[index];
    for (const nested of nestedPrograms(tokens, position, local)) {
      const inner = analyzeShell(nested, local, depth + 1);
      if (inner.deny) return inner;
      result.kill ||= inner.kill;
      result.lookup ||= inner.lookup;
    }
    const file = credentialWord(tokens, local);
    if (file) return denied("credential-file", credentialReason(file));
    const name = base(position.command?.value || "");
    const dir = recursiveRoot(name, position, nodes, local);
    if (dir) return denied("credential-directory", directoryReason(dir));
    const kill = killVerdict(name, position, program.separators, index);
    if (kill.deny) return kill;
    result.kill ||= kill.kill;
    result.lookup ||= kill.lookup;
  }
  if (result.kill && result.lookup) return denied("broad-kill", lookupKillReason(result.lookup));
  return result;
}

function collectStrings(value, key, out, depth = 0) {
  if (out.length >= MAX_STRINGS || depth > 12) return;
  if (typeof value === "string") {
    out.push({ key, value });
  } else if (Array.isArray(value)) {
    for (const item of value) collectStrings(item, key, out, depth + 1);
  } else if (value && typeof value === "object") {
    for (const [name, item] of Object.entries(value)) collectStrings(item, name, out, depth + 1);
  }
}

function baseDirs(payload) {
  const input = payload.tool_input || {};
  const dirs = [input.cwd, input.arguments?.cwd, payload.cwd]
    .filter((dir) => typeof dir === "string" && path.isAbsolute(dir))
    .map((dir) => path.normalize(dir));
  if (dirs.length === 0) dirs.push(process.cwd());
  return [...new Set(dirs)];
}

export function decide(payload, roots) {
  const homes = loadHomes(roots);
  if (homes.length === 0 || !payload || typeof payload !== "object") return { decision: "allow" };
  if (NAMES_ONLY_TOOLS.has(payload.tool_name)) return { decision: "allow" };
  let credentials = null;
  const ctx = {
    homes,
    bases: baseDirs(payload),
    vars: new Map(),
    credentials: () => (credentials ??= existingCredentials(homes)),
  };
  try {
    const strings = [];
    collectStrings(payload.tool_input, "", strings);
    for (const { key, value } of strings) {
      if (key === "command") {
        const verdict = analyzeShell(value, ctx);
        if (verdict.deny) return { decision: "deny", ...verdict.deny };
        continue;
      }
      const file = pathHit(expandWord(value, ctx.vars), ctx);
      if (file) return { decision: "deny", code: "credential-file", reason: credentialReason(file) };
    }
  } catch {
    const verdict = rawVerdict(JSON.stringify(payload.tool_input ?? ""), ctx);
    if (verdict.deny) return { decision: "deny", ...verdict.deny };
  }
  return { decision: "allow" };
}

function parseArguments(argv) {
  const result = { homes: [], command: null, cwd: "" };
  for (let index = 0; index < argv.length; index += 1) {
    const name = argv[index];
    if (!["--home", "--command", "--cwd"].includes(name)) throw new Error(`unknown argument: ${name}`);
    if (index + 1 >= argv.length) throw new Error(`${name} requires a value`);
    const value = argv[index + 1];
    index += 1;
    if (name === "--home") result.homes.push(value);
    else if (name === "--command") result.command = value;
    else result.cwd = value;
  }
  if (result.homes.length === 0) throw new Error("--home is required");
  return result;
}

function readPayload(args) {
  if (args.command !== null) {
    return { tool_name: "execute_bash", tool_input: { command: args.command }, cwd: args.cwd || process.cwd() };
  }
  const text = fs.readFileSync(0, "utf8");
  if (!text.trim()) return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function invokedDirectly() {
  const entry = process.argv[1];
  if (!entry) return false;
  const self = fileURLToPath(import.meta.url);
  try {
    return fs.realpathSync(entry) === fs.realpathSync(self);
  } catch {
    return entry === self;
  }
}

if (invokedDirectly()) {
  let args;
  try {
    args = parseArguments(process.argv.slice(2));
  } catch (error) {
    process.stderr.write(`fm-worker-guard-policy: ${error.message}\n`);
    process.exit(2);
  }
  const result = decide(readPayload(args), args.homes);
  if (result.decision === "allow") process.stdout.write("allow\n");
  else process.stdout.write(`deny\t${result.code}\t${result.reason.replace(/[\t\n]/g, " ")}\n`);
}
