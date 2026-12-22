import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, rmdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { count } from './count.mjs';

const directory = fileURLToPath(new URL('.', import.meta.url));

function runCli(...args) {
  return spawnSync(process.execPath, ['cli.mjs', ...args], {
    cwd: directory,
    encoding: 'utf8',
  });
}

function assertCliOutput(result, expected) {
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  assert.match(result.stdout, /^[^\r\n]+\r?\n$/);
  assert.deepEqual(JSON.parse(result.stdout), expected);
}

function assertCliError(result) {
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /^[^\r\n]+\r?\n$/);
}

test('count returns all four zero counts for empty and blank input', () => {
  const expected = { INFO: 0, WARN: 0, ERROR: 0, OTHER: 0 };
  assert.deepEqual(count(''), expected);
  assert.deepEqual(count(' \r\n\t\n\r'), expected);
});

test('count handles mixed line endings and standalone leading levels', () => {
  const input = '  info started\r\n\twArN\tcache\reRrOr\n\nINFORMATION\nERRORS\nWARN_1\nmessage INFO';
  assert.deepEqual(count(input), { INFO: 1, WARN: 1, ERROR: 1, OTHER: 4 });
});

test('CLI prints the sample totals as one JSON line', () => {
  assertCliOutput(runCli('sample.log'), { INFO: 2, WARN: 1, ERROR: 1, OTHER: 2 });
});

test('CLI reads a path containing spaces', (t) => {
  const fixtureDirectory = mkdtempSync(join(directory, '.log-count-test-'));
  const fixture = join(fixtureDirectory, 'with spaces.log');
  t.after(() => {
    rmSync(fixture, { force: true });
    rmdirSync(fixtureDirectory);
  });
  writeFileSync(fixture, 'INFO start\nERROR retry\n', { flag: 'wx' });
  assertCliOutput(runCli(fixture), { INFO: 1, WARN: 0, ERROR: 1, OTHER: 0 });
});

test('CLI rejects a missing argument with a stderr-only error', () => {
  assertCliError(runCli());
});

test('CLI rejects unreadable input with a stderr-only error', () => {
  assertCliError(runCli('.'));
  assertCliError(runCli(join('sample.log', 'missing.log')));
});
