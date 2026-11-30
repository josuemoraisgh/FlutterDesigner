import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { test } from 'node:test';
import { FramedJsonRpcClient, RpcError } from '../../src/core/engine/framedJsonRpc';
import { EditHistory } from '../../src/core/history/editHistory';
import { Methods, PROTOCOL_VERSION } from '../../src/core/runtime/protocol';
import { minimalDiff, positionAt } from '../../src/core/text/textDiff';
import { VmServiceClient } from '../../src/core/vmService/vmServiceClient';

test('minimalDiff finds the smallest replacement', () => {
  assert.deepEqual(minimalDiff('width: 100,', 'width: 200,'), { offset: 7, length: 1, replacement: '2' });
  assert.deepEqual(minimalDiff('abc', 'abc'), { offset: 3, length: 0, replacement: '' });
  assert.deepEqual(minimalDiff('', 'x'), { offset: 0, length: 0, replacement: 'x' });
  assert.deepEqual(positionAt('a\nbc\nd', 4), { line: 1, character: 2 });
});

test('history coalesces consecutive edits of the same property', () => {
  const h = new EditHistory(1000);
  h.push({ label: 'w', path: 'f', before: 'A', after: 'B', coalesceKey: 'k', time: 0 });
  h.push({ label: 'w', path: 'f', before: 'B', after: 'C', coalesceKey: 'k', time: 500 });
  h.push({ label: 'w', path: 'f', before: 'C', after: 'D', coalesceKey: 'k', time: 900 });
  assert.equal(h.peekUndo()?.before, 'A');
  assert.equal(h.peekUndo()?.after, 'D');
  h.push({ label: 'h', path: 'f', before: 'D', after: 'E', coalesceKey: 'other', time: 950 });
  h.push({ label: 'h', path: 'f', before: 'E', after: 'F', coalesceKey: 'other', time: 5000 });
  assert.equal(h.commitUndo()?.after, 'F');
  assert.equal(h.commitUndo()?.after, 'E');
  assert.equal(h.commitUndo()?.after, 'D');
  assert.equal(h.canUndo, false);
  assert.equal(h.commitRedo()?.after, 'D');
  h.push({ label: 'x', path: 'f', before: 'D', after: 'Z', time: 6000 });
  assert.equal(h.canRedo, false, 'a new edit clears redo');
});

test('framed JSON-RPC: noise tolerance, multi-byte bodies, errors', async () => {
  let sent = Buffer.alloc(0);
  const client = new FramedJsonRpcClient((data) => (sent = Buffer.concat([sent, data])));
  const reply = (obj: unknown) => {
    const body = Buffer.from(JSON.stringify(obj), 'utf8');
    return Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]);
  };
  const ok = client.request<{ text: string }>('echo', { text: 'ação' });
  const fail = client.request('fail');
  assert.match(sent.toString(), /"method":"echo"/);
  const both = Buffer.concat([
    Buffer.from('Building package executable...\n'),
    reply({ jsonrpc: '2.0', id: 1, result: { text: 'ação' } }),
    reply({ jsonrpc: '2.0', id: 2, error: { code: -32000, message: 'Nope', data: { code: 'nodeNotFound' } } }),
  ]);
  client.receive(both.subarray(0, 40));
  client.receive(both.subarray(40));
  assert.deepEqual(await ok, { text: 'ação' });
  await assert.rejects(fail, (e: unknown) => e instanceof RpcError && e.code === 'nodeNotFound');
});

test('VM service URIs normalize to WebSocket endpoints', () => {
  assert.equal(VmServiceClient.toWebSocketUri('http://127.0.0.1:1234/abc=/'), 'ws://127.0.0.1:1234/abc=/ws');
  assert.equal(VmServiceClient.toWebSocketUri('ws://127.0.0.1:1234/abc=/ws'), 'ws://127.0.0.1:1234/abc=/ws');
});

test('TS protocol mirrors the Dart runtime protocol', () => {
  const dart = fs.readFileSync(
    path.join(__dirname, '..', '..', '..', '..', 'flutter_designer_runtime', 'lib', 'src', 'protocol.dart'),
    'utf8',
  );
  assert.match(dart, new RegExp(`static const String version = '${PROTOCOL_VERSION.replace(/\./g, '\\.')}'`));
  for (const method of Object.values(Methods)) {
    assert.match(dart, new RegExp(`static const String \\w+ = '${method}';`), `method ${method} missing in Dart`);
  }
});
