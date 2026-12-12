// editors/pi/client.ts: a language client for treesitter-lsp over standard input and output.
import { spawn, type ChildProcess } from "node:child_process";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export interface Position {
  line: number;
  character: number;
}

export interface Range {
  start: Position;
  end: Position;
}

export interface Diagnostic {
  range: Range;
  message: string;
}

interface Pending {
  resolve(value: unknown): void;
  reject(error: Error): void;
}

interface Waiter {
  version: number;
  resolve(diagnostics: Diagnostic[] | undefined): void;
}

const HEADER_END = Buffer.from("\r\n\r\n");
const SHUTDOWN_TIMEOUT = 1000;

// Starts the server on first use with the given working directory as its workspace folder, keeps the files it is
// asked about open, and restarts the server on the next request after it exits.
export class Client {
  readonly command: string;
  readonly queryDirectories: string[];
  private child: ChildProcess | undefined;
  private ready: Promise<void> | undefined;
  private buffer = Buffer.alloc(0);
  private nextId = 1;
  private pending = new Map<number, Pending>();
  private documents = new Map<string, { version: number; text: string }>();
  private published = new Map<string, { version: number; diagnostics: Diagnostic[] }>();
  private waiters = new Map<string, Waiter[]>();

  constructor(command: string, queryDirectories: string[]) {
    this.command = command;
    this.queryDirectories = queryDirectories;
  }

  // Sends request *method* after opening or updating *path* from disk; *params* receives the document's URI.
  async request(root: string, path: string, method: string, params: (uri: string) => object, signal?: AbortSignal): Promise<unknown> {
    await this.start(root);
    return this.send(method, params(this.open(path)), signal);
  }

  // Sends request *method* that names no document.
  async call(root: string, method: string, params: object, signal?: AbortSignal): Promise<unknown> {
    await this.start(root);
    return this.send(method, params, signal);
  }

  // Returns the syntax errors of *path* as on disk, or undefined when the server does not answer within *timeout* ms.
  async diagnostics(root: string, path: string, timeout: number): Promise<Diagnostic[] | undefined> {
    await this.start(root);
    const uri = this.open(path);
    const version = this.documents.get(uri)!.version;
    const known = this.published.get(uri);
    if (known && known.version >= version) return known.diagnostics;
    return new Promise((resolve) => {
      const waiter: Waiter = { version, resolve };
      const list = this.waiters.get(uri) ?? [];
      list.push(waiter);
      this.waiters.set(uri, list);
      setTimeout(() => {
        const current = this.waiters.get(uri);
        const index = current?.indexOf(waiter) ?? -1;
        if (index < 0) return;
        current!.splice(index, 1);
        resolve(undefined);
      }, timeout).unref();
    });
  }

  async stop(): Promise<void> {
    const child = this.child;
    if (!child) return;
    try {
      await Promise.race([
        this.send("shutdown", null),
        new Promise((resolve) => setTimeout(resolve, SHUTDOWN_TIMEOUT).unref()),
      ]);
      this.write({ jsonrpc: "2.0", method: "exit" });
    } catch {
      // the server is gone already
    }
    this.reset(child, new Error("treesitter-lsp stopped"));
    child.kill();
  }

  private start(root: string): Promise<void> {
    this.ready ??= this.launch(root);
    return this.ready;
  }

  private async launch(root: string): Promise<void> {
    const child = spawn(this.command, ["--stdio"], { cwd: root, stdio: ["pipe", "pipe", "ignore"] });
    this.child = child;
    const failed = new Promise<never>((_, reject) => {
      child.once("error", (error) => {
        this.reset(child, error);
        reject(new Error(`cannot start ${this.command}: ${error.message}`));
      });
    });
    failed.catch(() => {});
    child.once("exit", () => this.reset(child, new Error(`${this.command} exited`)));
    child.stdin!.on("error", () => {});
    child.stdout!.on("data", (chunk: Buffer) => this.receive(chunk));
    const uri = pathToFileURL(root).href;
    await Promise.race([
      failed,
      this.send("initialize", {
        processId: process.pid,
        rootUri: uri,
        workspaceFolders: [{ uri, name: root }],
        capabilities: {},
        initializationOptions: { queryDirectories: this.queryDirectories },
      }),
    ]);
    this.write({ jsonrpc: "2.0", method: "initialized", params: {} });
  }

  // Opens *path* or sends its new text when it changed on disk; returns its URI. Closes it when it is unreadable.
  private open(path: string): string {
    const uri = pathToFileURL(path).href;
    let text: string;
    try {
      text = readFileSync(path, "utf8");
    } catch (error) {
      if (this.documents.delete(uri)) {
        this.published.delete(uri);
        this.write({ jsonrpc: "2.0", method: "textDocument/didClose", params: { textDocument: { uri } } });
      }
      throw error;
    }
    const known = this.documents.get(uri);
    if (!known) {
      this.documents.set(uri, { version: 1, text });
      this.write({
        jsonrpc: "2.0",
        method: "textDocument/didOpen",
        params: { textDocument: { uri, languageId: "", version: 1, text } },
      });
    } else if (known.text !== text) {
      known.version += 1;
      known.text = text;
      this.write({
        jsonrpc: "2.0",
        method: "textDocument/didChange",
        params: { textDocument: { uri, version: known.version }, contentChanges: [{ text }] },
      });
    }
    return uri;
  }

  private send(method: string, params: unknown, signal?: AbortSignal): Promise<unknown> {
    signal?.throwIfAborted();
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const abort = () => {
        this.pending.delete(id);
        reject(signal!.reason instanceof Error ? signal!.reason : new Error("aborted"));
      };
      signal?.addEventListener("abort", abort, { once: true });
      this.pending.set(id, {
        resolve: (value) => {
          signal?.removeEventListener("abort", abort);
          resolve(value);
        },
        reject: (error) => {
          signal?.removeEventListener("abort", abort);
          reject(error);
        },
      });
      this.write({ jsonrpc: "2.0", id, method, params });
    });
  }

  private write(message: object): void {
    const body = Buffer.from(JSON.stringify(message));
    this.child?.stdin?.write(Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]));
  }

  private receive(chunk: Buffer): void {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    for (;;) {
      const end = this.buffer.indexOf(HEADER_END);
      if (end < 0) return;
      const length = Number(/Content-Length:\s*(\d+)/i.exec(this.buffer.subarray(0, end).toString("ascii"))?.[1]);
      const start = end + HEADER_END.length;
      if (!Number.isFinite(length) || this.buffer.length < start + length) return;
      const body = this.buffer.subarray(start, start + length).toString("utf8");
      this.buffer = this.buffer.subarray(start + length);
      this.dispatch(JSON.parse(body));
    }
  }

  private dispatch(message: { id?: number; method?: string; params?: any; result?: unknown; error?: { message: string } }): void {
    if (message.method === "textDocument/publishDiagnostics") {
      const { uri, version, diagnostics } = message.params;
      if (typeof version !== "number") return;
      this.published.set(uri, { version, diagnostics });
      const list = this.waiters.get(uri);
      if (!list) return;
      const remaining = list.filter((waiter) => {
        if (version < waiter.version) return true;
        waiter.resolve(diagnostics);
        return false;
      });
      if (remaining.length) this.waiters.set(uri, remaining);
      else this.waiters.delete(uri);
      return;
    }
    if (message.method !== undefined || message.id === undefined) return;
    const pending = this.pending.get(message.id);
    if (!pending) return;
    this.pending.delete(message.id);
    if (message.error) pending.reject(new Error(message.error.message));
    else pending.resolve(message.result);
  }

  // Forgets the state of *child* when it is the current server, rejecting its requests with *error*.
  private reset(child: ChildProcess, error: Error): void {
    if (this.child !== child) return;
    this.child = undefined;
    this.ready = undefined;
    this.buffer = Buffer.alloc(0);
    for (const pending of this.pending.values()) pending.reject(error);
    this.pending.clear();
    this.documents.clear();
    this.published.clear();
    for (const list of this.waiters.values()) for (const waiter of list) waiter.resolve(undefined);
    this.waiters.clear();
  }
}
