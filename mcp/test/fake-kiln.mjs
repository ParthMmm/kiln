#!/usr/bin/env node
import { appendFileSync, copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import path from "node:path";

const raw = process.argv.slice(2);
let dataDir = process.env.FAKE_KILN_DIR ?? "";
const args = [];
for (let i = 0; i < raw.length; i += 1) {
  if (raw[i] === "--dir" && raw[i + 1] !== undefined) {
    dataDir = raw[i + 1];
    i += 1;
  } else {
    args.push(raw[i]);
  }
}
const logFile = process.env.FAKE_KILN_LOG;
if (logFile) {
  appendFileSync(logFile, `${JSON.stringify({ args: raw, argv: args, cwd: process.cwd() })}\n`);
}
const fixture = process.env.FAKE_KILN_FIXTURE;
const stateFile = path.join(dataDir || "/tmp", "fake-kiln-state.json");
const loadState = () => {
  try {
    return JSON.parse(readFileSync(stateFile, "utf8"));
  } catch {
    return { next: 1, files: {} };
  }
};
const saveState = (state) => {
  mkdirSync(path.dirname(stateFile), { recursive: true });
  writeFileSync(stateFile, JSON.stringify(state));
};
const nextId = (state) => {
  const id = `fake-${state.next}`;
  state.next += 1;
  return id;
};
const makePicture = (state, id) => {
  const outDir = path.join(dataDir, "out");
  mkdirSync(outDir, { recursive: true });
  const file = path.join(outDir, `${id}.png`);
  if (fixture && existsSync(fixture)) copyFileSync(fixture, file);
  else writeFileSync(file, Buffer.from([137, 80, 78, 71]));
  state.files[id] = file;
  saveState(state);
  const doneDir = path.join(dataDir, "done");
  mkdirSync(doneDir, { recursive: true });
  const done = {
    event: "done",
    id,
    file,
    seed: 42,
    width: 64,
    height: 64,
    seconds: 0.01,
    warm: true,
    recipe: "z-image-turbo",
    facts: { fake: true },
  };
  writeFileSync(path.join(doneDir, `${id}.json`), JSON.stringify(done));
  return done;
};
const readStdin = () => {
  try {
    return readFileSync(0, "utf8");
  } catch {
    return "";
  }
};
const emitEvents = (done) => {
  process.stdout.write(`${JSON.stringify({ event: "queued", id: done.id, ahead: 0 })}\n`);
  process.stdout.write(`${JSON.stringify({ event: "started", id: done.id })}\n`);
  process.stdout.write(`${JSON.stringify(done)}\n`);
};

const verb = args[0] ?? "";
const rest = args.slice(1);
if (verb === "recipes") {
  const name = rest.find((a) => !a.startsWith("--"));
  if (name) process.stdout.write(`${JSON.stringify({ name, about: "fake recipe", takes: { width: 64, height: 64 } })}\n`);
  else process.stdout.write(`${JSON.stringify([{ name: "moss" }, { name: "z-image-turbo" }])}\n`);
} else if (verb === "doctor") {
  const recipe = rest.find((a) => !a.startsWith("--")) ?? "moss";
  process.stdout.write(`${JSON.stringify({ ok: true, recipe, missing: [] })}\n`);
} else if (verb === "status") {
  process.stdout.write(`${JSON.stringify({ state: "warm", running: [{ id: "fake-run", progress: 1 }], waiting: [] })}\n`);
} else if (verb === "draw") {
  const detach = rest.includes("--detach");
  const state = loadState();
  const id = nextId(state);
  if (detach) {
    saveState(state);
    process.stdout.write(`${id}\n`);
  } else {
    const jobText = readStdin();
    let job = {};
    try {
      job = JSON.parse(jobText);
    } catch {
      job = {};
    }
    const done = makePicture(state, id);
    done.prompt = job.prompt;
    emitEvents(done);
  }
} else if (verb === "again") {
  const detach = rest.includes("--detach");
  const state = loadState();
  const id = nextId(state);
  if (detach) {
    saveState(state);
    process.stdout.write(`${id}\n`);
  } else {
    const done = makePicture(state, id);
    emitEvents(done);
  }
} else if (verb === "wait") {
  const ids = rest.filter((a) => !a.startsWith("--"));
  const state = loadState();
  for (const id of ids) {
    if (!state.files[id]) makePicture(state, id);
    process.stdout.write(`${state.files[id]}\n`);
  }
} else if (verb === "approved") {
  if (rest.includes("--accept")) process.stdout.write("accepted\n");
  else process.stdout.write("moss: holds\n");
} else if (verb === "run") {
  const state = loadState();
  const id = nextId(state);
  if (rest.includes("--list")) {
    process.stdout.write(`${JSON.stringify([{ name: "prompt", type: "text", default: "a tree" }])}\n`);
  } else if (rest.includes("--detach")) {
    saveState(state);
    process.stdout.write(`${id}\n`);
  } else {
    const done = makePicture(state, id);
    done.files = [done.file];
    delete done.file;
    emitEvents(done);
  }
} else if (verb === "stop") {
  process.stdout.write("stopped\n");
} else if (verb === "warm") {
  process.stdout.write("warm\n");
} else if (verb === "sheet") {
  process.stdout.write(`${JSON.stringify({ sheet: path.join(dataDir, "sheets", "fake.png"), tries: 1 })}\n`);
} else if (verb === "upscale") {
  const detach = rest.includes("--detach");
  const state = loadState();
  const id = nextId(state);
  if (detach) {
    saveState(state);
    process.stdout.write(`${id}\n`);
  } else {
    const done = makePicture(state, id);
    emitEvents(done);
  }
} else {
  process.stderr.write(`fake-kiln: unknown verb ${verb}\n`);
  process.exit(2);
}
