// Run with node tests/lifecycle.mjs. The candidate and trust settings live under a temporary home.
// Uses a tested Codex CLI version, PowerShell 7, and Node.js with no npm dependencies.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { access, cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join, relative, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const skill = fileURLToPath(new URL('../skills/doc-dev/', import.meta.url));
const hookExample = fileURLToPath(new URL('../config/hooks.example.json', import.meta.url));
const marker = '[doc-dev: recovery required]';
const timeout = 30_000;
const compactPrompt = 'Create the lifecycle test checkpoint summary.';

function run(command, args, options) {
  const result = spawnSync(command, args, {
    ...options, encoding: 'utf8', timeout, windowsHide: true,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `${command} ${args[0]} failed: ${result.stderr}`);
  return result.stdout.trim();
}

class AppServer {
  messages = [];
  stderr = '';
  nextId = 0;

  constructor(options) {
    this.child = spawn('codex', ['app-server', '--stdio'], {
      ...options, windowsHide: true,
    });
    this.closed = new Promise((resolveClose) => this.child.once('close', resolveClose));
    this.child.on('error', (error) => { this.error = error; });
    this.child.stdin.on('error', (error) => { this.error = error; });
    this.child.stderr.setEncoding('utf8').on('data', (chunk) => { this.stderr += chunk; });
    createInterface({ input: this.child.stdout }).on('line', (line) => {
      try {
        this.messages.push(JSON.parse(line));
      } catch (error) {
        this.error = new Error('Invalid app-server JSON', { cause: error });
      }
    });
  }

  async wait(find, description) {
    const deadline = Date.now() + timeout;
    while (Date.now() < deadline) {
      if (this.error) throw this.error;
      const message = this.messages.find(find);
      if (message) return message;
      assert.equal(this.child.exitCode, null, `App server exited while awaiting ${description}`);
      await delay(25);
    }
    throw new Error(`Timed out waiting for ${description}`);
  }

  async request(method, params) {
    const id = ++this.nextId;
    this.child.stdin.write(JSON.stringify({ method, params, id }) + '\n');
    const reply = await this.wait((message) => message.id === id, method);
    assert.equal(reply.error, undefined, `${method}: ${JSON.stringify(reply.error)}`);
    return reply.result;
  }

  async initialize() {
    await this.request('initialize', {
      clientInfo: { name: 'doc-dev-lifecycle-test', version: '1' },
      capabilities: { experimentalApi: true },
    });
    this.child.stdin.write('{"method":"initialized"}\n');
  }

  async close() {
    this.child.stdin.end();
    const fallback = setTimeout(() => this.child.kill(), 5_000);
    try {
      return await this.closed;
    } finally {
      clearTimeout(fallback);
    }
  }
}

function fakeResponses() {
  const expected = [];
  const requests = [];
  const errors = [];
  const server = createServer(async (req, res) => {
    try {
      assert.equal(req.method, 'POST');
      assert.equal(req.url, '/v1/responses');
      assert.equal(req.headers.authorization, undefined);
      req.setEncoding('utf8');
      let body = '';
      for await (const chunk of req) body += chunk;
      const request = JSON.parse(body);
      const reply = expected.shift();
      assert.ok(reply, 'Unexpected model request');
      requests.push({ label: reply.label, request });
      if (reply.beforeReply) await reply.beforeReply();
      const id = `resp_${requests.length}`;
      const item = typeof reply.output === 'string'
        ? { id: `msg_${id}`, type: 'message', role: 'assistant',
            content: [{ type: 'output_text', text: reply.output }] }
        : reply.output;
      const tokens = reply.tokens ?? 120;
      const events = [
        { type: 'response.created', response: { id } },
        { type: 'response.output_item.done', item },
        { type: 'response.completed', response: {
          id, usage: { input_tokens: tokens, output_tokens: 0, total_tokens: tokens },
        } },
      ];
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      res.end(events.map((event) => `data: ${JSON.stringify(event)}\n\n`).join(''));
    } catch (error) {
      errors.push(`${req.method} ${req.url}: ${error.message}`);
      res.writeHead(400).end();
    }
  });
  // External HTTP(S) attempts are routed here by the child's proxy settings.
  server.on('connect', (request, socket) => {
    errors.push(`Unexpected external connection: ${request.url}`);
    socket.end('HTTP/1.1 403 Forbidden\r\n\r\n');
  });
  return { server, expected, requests, errors };
}

function modelMessages(request) {
  return request.input.filter((item) => item.type === 'message').map((item) => ({
    role: item.role,
    text: item.content.map((part) => part.text ?? '').join('\n'),
  }));
}

function assertRecovery(request, source, skillPath) {
  const messages = modelMessages(request);
  const recovery = messages.filter((message) => message.text.includes(marker));
  assert.equal(recovery.length, 1, `Expected one recovery message after ${source}`);
  assert.equal(recovery[0].role, 'developer');
  const { text } = recovery[0];
  assert.ok(text.includes(`Source: ${source}. Task directory: .doc-dev/tasks/test`));
  const stateOffset = text.indexOf('STATE_DATA_JSON:');
  assert.ok(stateOffset >= 0 && text.slice(stateOffset).includes('CHECKPOINT_BODY'), 'Missing STATE data');
  const instructions = text.slice(0, stateOffset);
  for (const path of [
    skillPath.replaceAll('\\', '/'),
    'references/recovery.md',
    'references/documentation.md',
    'references/checkpoint.md',
    'scripts/state.ps1 save',
  ]) {
    assert.ok(instructions.includes(path), `Missing ${path} in recovery instructions after ${source}`);
  }
  assert.ok(!text.includes('LOG_BODY_NOT_FOR_INJECTION'));
  assert.ok(!text.includes('Treat the text after `$doc-dev` as a chat request.'), 'Hook embedded the skill body');
  return text;
}

async function observeHookTrust(app, cwd, hooksPath, expectedHooks, configPath) {
  const list = async () => {
    const { data: [entry] } = await app.request('hooks/list', { cwds: [cwd] });
    assert.deepEqual(entry.errors, []);
    return entry.hooks;
  };
  const hooks = await list();
  assert.equal(hooks.length, expectedHooks.size);
  for (const hook of hooks) {
    const expected = expectedHooks.get(hook.eventName);
    assert.ok(expected, 'Unexpected hook event');
    assert.equal(hook.handlerType, 'command');
    assert.equal(hook.command, expected.command);
    assert.equal(hook.matcher, expected.matcher);
    assert.equal(resolve(hook.sourcePath), hooksPath);
    assert.ok(hook.enabled && !hook.async);
    assert.equal(hook.trustStatus, 'untrusted', 'Expected a fresh isolated hook trust state');
  }
  await app.request('config/batchWrite', {
    filePath: configPath,
    reloadUserConfig: true,
    edits: [{
      keyPath: 'hooks.state',
      value: Object.fromEntries(hooks.map((hook) => [hook.key, { trusted_hash: hook.currentHash }])),
      mergeStrategy: 'upsert',
    }],
  });
  const runnableHooks = (await list()).filter((item) =>
    item.enabled && ['trusted', 'managed'].includes(item.trustStatus));
  assert.deepEqual(runnableHooks.map((item) => item.key).sort(), hooks.map((item) => item.key).sort());
}

async function startTurn(app, threadId, text, skillPath) {
  const input = [{ type: 'text', text, text_elements: [] }];
  if (skillPath) input.push({ type: 'skill', name: 'doc-dev', path: skillPath });
  const { turn } = await app.request('turn/start', {
    threadId,
    input,
  });
  const { params } = await app.wait((message) =>
    message.method === 'turn/completed' && message.params.threadId === threadId &&
    message.params.turn.id === turn.id, `turn '${text}'`);
  assert.equal(params.turn.status, 'completed', JSON.stringify(params.turn.error));
  return turn.id;
}

async function main(root) {
  const cwd = join(root, 'workspace');
  const codexHome = join(root, 'codex-home');
  const configPath = join(codexHome, 'config.toml');
  const hooksPath = join(codexHome, 'hooks.json');
  const tempSkill = join(codexHome, 'skills', 'doc-dev');
  const skillPath = join(tempSkill, 'SKILL.md');
  const scripts = join(tempSkill, 'scripts');
  const taskDir = join(cwd, '.doc-dev', 'tasks', 'test');
  await mkdir(taskDir, { recursive: true });
  await cp(skill, tempSkill, { recursive: true });
  const metadata = {
    task: 'test', status: 'active', phase: 'explore',
    revision: 1, updated: '2026-01-01T00:00:00Z',
  };
  await writeFile(join(taskDir, 'STATE.md'), [
    '# Isolated lifecycle test', '', '```json', JSON.stringify(metadata), '```',
    '', 'CHECKPOINT_BODY', '- Watch: verification.log', '',
  ].join('\n'));
  const log = join(cwd, 'verification.log');
  await writeFile(log, 'LOG_BODY_NOT_FOR_INJECTION');
  const hookConfig = JSON.parse(await readFile(hookExample, 'utf8'));
  const expectedHooks = new Map();
  for (const [event, groups] of Object.entries(hookConfig.hooks)) {
    const [{ matcher, hooks: [handler] }] = groups;
    handler.command = handler.command.replace('YOUR_CODEX_HOME', codexHome.replaceAll('\\', '/'));
    expectedHooks.set(event[0].toLowerCase() + event.slice(1), { matcher, command: handler.command });
  }
  await writeFile(hooksPath, JSON.stringify(hookConfig));

  const mock = fakeResponses();
  mock.server.listen(0, '127.0.0.1');
  await once(mock.server, 'listening');
  const url = `http://127.0.0.1:${mock.server.address().port}`;
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) =>
    /^(Path|PATHEXT|SystemRoot|SystemDrive|ComSpec|WINDIR|ProgramFiles|ProgramFiles\(x86\)|ProgramW6432|ProgramData|ALLUSERSPROFILE|TEMP|TMP)$/i.test(name)));
  Object.assign(env, {
    CODEX_HOME: codexHome,
    USERPROFILE: root, HOME: root, APPDATA: root, LOCALAPPDATA: root,
    HTTP_PROXY: url, HTTPS_PROXY: url, ALL_PROXY: url, NO_PROXY: '127.0.0.1',
  });
  const options = { cwd, env };
  let app;
  try {
    const cli = run('codex', ['--version'], options);
    assert.ok(['codex-cli 0.172.0', 'codex-cli 0.179.0'].includes(cli), `Untested CLI version: ${cli}`);
    await writeFile(configPath, `model = "gpt-5.4"
model_provider = "lifecycle"
model_context_window = 200000
model_auto_compact_token_limit = 50000
compact_prompt = "${compactPrompt}"
chatgpt_base_url = "${url}"
cli_auth_credentials_store = "file"
approval_policy = "never"
sandbox_mode = "read-only"
web_search = "disabled"

[model_providers.lifecycle]
name = "Lifecycle"
base_url = "${url}/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
stream_max_retries = 0
request_max_retries = 0

[features]
hooks = true
apps = false
plugins = false
remote_plugin = false
shell_snapshot = false
`);
    app = new AppServer(options);
    await app.initialize();
    await observeHookTrust(app, cwd, hooksPath, expectedHooks, configPath);

    const runtimeFile = (threadId) => join(cwd, '.doc-dev', 'runtime', `${threadId}.json`);
    const assertRuntime = async (threadId, trigger) => {
      const raw = await readFile(runtimeFile(threadId), 'utf8');
      const record = JSON.parse(raw);
      assert.deepEqual(Object.keys(record).sort(), [
        'cwd', 'files', 'head', 'revision', 'stateHash', 'task', 'thread', 'trigger',
      ]);
      assert.equal(record.trigger, trigger);
      assert.equal(record.thread, threadId);
      assert.equal(record.task, 'test');
      assert.equal(record.revision, 1);
      assert.ok(record.files['verification.log'].length > 0);
      assert.ok(!raw.includes('CHECKPOINT_BODY'));
      assert.ok(!raw.includes('LOG_BODY_NOT_FOR_INJECTION'));
      return raw;
    };
    const assertRuntimeConsumed = (threadId) =>
      assert.rejects(access(runtimeFile(threadId)), { code: 'ENOENT' });

    const seed = async (label) => {
      const { thread } = await app.request('thread/start', { cwd });
      assert.match(thread.id, /^[a-f0-9-]{36}$/);
      mock.expected.push({ label, output: 'Seed reply.' });
      await startTurn(app, thread.id, '$doc-dev resume test', skillPath);
      const { request } = mock.requests.at(-1);
      const messages = modelMessages(request);
      assert.ok(
        messages.some(({ role, text }) =>
          role === 'user' && text.includes('Treat the text after `$doc-dev` as a chat request.')),
        'Explicit invocation did not load the doc-dev skill body',
      );
      assert.ok(messages.every((message) => !message.text.includes(marker)));
      await assert.rejects(access(runtimeFile(thread.id)), { code: 'ENOENT' });
      run('pwsh', [
        '-NoLogo', '-NoProfile', '-NonInteractive', '-File', join(scripts, 'session.ps1'),
        'bind', '-TaskId', 'test',
      ], { cwd, env: { ...env, CODEX_THREAD_ID: thread.id } });
      return thread.id;
    };

    let threadId = await seed('manual seed');
    mock.expected.push({
      label: 'manual summary', output: 'Manual checkpoint.',
      beforeReply: async () => {
        await assertRuntime(threadId, 'manual');
        await writeFile(log, 'LOG_BODY_NOT_FOR_INJECTION: newly failed');
      },
    });
    await app.request('thread/compact/start', { threadId });
    const compacted = await app.wait((message) =>
      message.method === 'item/completed' && message.params.threadId === threadId &&
      message.params.item.type === 'contextCompaction', 'manual compaction');
    await app.wait((message) =>
      message.method === 'turn/completed' && message.params.threadId === threadId &&
      message.params.turn.id === compacted.params.turnId, 'manual compaction turn');
    assert.ok(modelMessages(mock.requests.at(-1).request).some((message) =>
      message.text.includes(compactPrompt)));
    mock.expected.push({ label: 'after manual compact', output: 'Manual continuation.' });
    await startTurn(app, threadId, 'Continue after the checkpoint.');
    const recovered = assertRecovery(mock.requests.at(-1).request, 'compact', skillPath);
    assert.ok(recovered.includes('Watched files differ from saved checkpoint: verification.log'));
    await assertRuntimeConsumed(threadId);
    console.log('PASS manual compact: next turn reports the observed difference and consumes the record');

    threadId = await seed('auto seed');
    mock.expected.push(
      { label: 'auto trigger', tokens: 60000, output: {
        type: 'function_call', name: 'lifecycle_test_unknown_tool',
        call_id: 'call_lifecycle', arguments: '{}',
      } },
      { label: 'auto summary', output: 'Automatic checkpoint.', beforeReply: () => assertRuntime(threadId, 'auto') },
      { label: 'after auto compact', output: 'Same-turn continuation.' },
    );
    const turnId = await startTurn(app, threadId, 'Run the additional step.');
    assert.ok(app.messages.some((message) =>
      message.method === 'item/completed' && message.params.threadId === threadId &&
      message.params.turnId === turnId && message.params.item.type === 'contextCompaction'));
    const [trigger, summary, continuation] = mock.requests.slice(-3).map(({ request }) => request);
    assert.ok(modelMessages(trigger).every((message) => !message.text.includes(marker)));
    assert.ok(modelMessages(summary).some((message) => message.text.includes(compactPrompt)));
    assertRecovery(continuation, 'compact', skillPath);
    await assertRuntimeConsumed(threadId);
    console.log('PASS automatic compact: same-turn continuation receives recovery context and consumes the record');

    threadId = await seed('resume seed');
    run('pwsh', [
      '-NoLogo', '-NoProfile', '-NonInteractive', '-File', join(scripts, 'pre-compact.ps1'),
    ], { ...options, input: JSON.stringify({
      cwd, session_id: threadId, hook_event_name: 'PreCompact', trigger: 'manual',
    }) });
    const pending = await assertRuntime(threadId, 'manual');
    await writeFile(log, 'LOG_BODY_NOT_FOR_INJECTION: changed before restart');
    assert.equal(await app.close(), 0, 'Initial app server failed to shut down cleanly');
    app = new AppServer(options);
    await app.initialize();
    const { thread } = await app.request('thread/resume', { threadId, cwd });
    assert.equal(thread.id, threadId);
    mock.expected.push({ label: 'after resume', output: 'Resumed reply.' });
    await startTurn(app, threadId, 'Continue after reopening.');
    const resumed = assertRecovery(mock.requests.at(-1).request, 'resume', skillPath);
    assert.ok(!resumed.includes('Watched files differ from saved checkpoint: verification.log'));
    assert.equal(await readFile(runtimeFile(threadId), 'utf8'), pending);
    console.log('PASS resume: first request after restart receives recovery context and leaves the pending record intact');

    assert.equal(await app.close(), 0, 'Resumed app server failed to shut down cleanly');
    assert.deepEqual(mock.expected, []);
    assert.deepEqual(mock.errors, []);
  } catch (error) {
    const evidence = {
      responses: mock.requests.map(({ label }) => label),
      mockErrors: mock.errors,
      events: app?.messages.filter((message) => /^(hook\/|error|configWarning|warning)/.test(message.method)),
      stderr: app?.stderr.slice(-5000),
    };
    console.error(JSON.stringify(evidence, null, 2));
    throw error;
  } finally {
    if (app) await app.close();
    mock.server.closeAllConnections();
    await new Promise((done) => mock.server.close(done));
  }
}

const root = await realpath(await mkdtemp(join(tmpdir(), 'doc-dev-lifecycle-')));
try {
  await main(root);
} finally {
  assert.match(relative(await realpath(tmpdir()), root), /^doc-dev-lifecycle-[a-z0-9]+$/i);
  await rm(root, { recursive: true, force: true, maxRetries: 3 });
}
