import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtemp, writeFile, chmod, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

test('real MCP stdio handshake, discovery, calls, errors, and isolated clients', async () => {
  const directory = await mkdtemp(join(tmpdir(), '3po-mcp-test-'));
  const token = 'fictional-test-credential-'.repeat(4);
  const requests = [];
  let activeToken = token;
  const bridge = http.createServer(async (request, response) => {
    assert.equal(request.url, '/bridge');
    assert.equal(request.headers.authorization, `Bearer ${activeToken}`);
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const value = JSON.parse(Buffer.concat(chunks));
    requests.push(value);
    response.setHeader('content-type', 'application/json');
    if (value.method === 'tools/list') response.end(JSON.stringify({ tools: [{ name: 'read_reminders', inputSchema: { type: 'object', properties: {} } }] }));
    else if (value.name === 'read_reminders') response.end(JSON.stringify({ reminders: [{ id: 'fictional', title: 'Read a paper' }] }));
    else if (value.name === 'change_calendar') response.end(JSON.stringify({ requestID: value.arguments.requestID, status: 'completed', verified: true }));
    else response.end(JSON.stringify({ error: 'Read the exact item first. No change was attempted.' }));
  });
  await new Promise(resolve => bridge.listen(0, '127.0.0.1', resolve));
  const configurationFile = join(directory, 'connection.json');
  const configuration = { url: `http://127.0.0.1:${bridge.address().port}/bridge`, token };
  await writeFile(configurationFile, JSON.stringify(configuration), { mode: 0o600 });
  const clients = [];
  async function connect(name) {
    const client = new Client({ name, version: '1' });
    const transport = new StdioClientTransport({ command: process.execPath, args: [fileURLToPath(new URL('../server.mjs', import.meta.url))], env: { PATH: process.env.PATH, THREEPO_MCP_CONNECTION_FILE: configurationFile }, stderr: 'pipe' });
    await client.connect(transport); clients.push(client); return client;
  }
  try {
    const claude = await connect('fictional-claude');
    assert.equal(claude.getServerVersion().name, '3po');
    assert.match(claude.getInstructions(), /permission HERE/);
    assert.match(claude.getInstructions(), /read-only/);
    assert.equal((await claude.listResources()).resources[0].uri, '3po://guide');
    assert.match((await claude.readResource({ uri: '3po://guide' })).contents[0].text, /tool approval/);
    assert.equal((await claude.listPrompts()).prompts[0].name, '3po-assistant');
    assert.match((await claude.getPrompt({ name: '3po-assistant' })).messages[0].content.text, /about_3po/);
    assert.equal((await claude.listTools()).tools[0].name, 'read_reminders');
    const read = await claude.callTool({ name: 'read_reminders', arguments: {} });
    assert.equal(read.structuredContent.reminders[0].id, 'fictional');
    const requestID = '1f6ae9d2-d530-474c-842f-b66edb4ea4d9';
    const pending = await claude.callTool({ name: 'change_calendar', arguments: { requestID } });
    assert.equal(pending.structuredContent.verified, true);
    assert.equal(pending.structuredContent.status, 'completed');
    assert.equal(requests.at(-1).arguments.requestID, requestID);
    const failure = await claude.callTool({ name: 'read_item_details', arguments: {} });
    assert.equal(failure.isError, true);
    assert.match(failure.content[0].text, /exact item/);
    const chatgpt = await connect('fictional-chatgpt-tunnel');
    await chatgpt.callTool({ name: 'read_reminders', arguments: {} });
    const calls = requests.filter(value => value.method === 'tools/call');
    assert.equal(calls[0].client, 'fictional-claude');
    assert.equal(calls.at(-1).client, 'fictional-chatgpt-tunnel');
    assert.notEqual(calls[0].session, calls.at(-1).session);
    assert.equal(new Set(calls.slice(0, 3).map(value => value.session)).size, 1);
    // A restarted app rotates its credential; the adapter rereads it without
    // ever retrying a submitted request or caching a revoked bearer token.
    activeToken = 'rotated-fictional-test-credential-'.repeat(3);
    await writeFile(configurationFile, JSON.stringify({ ...configuration, token: activeToken }));
    await claude.callTool({ name: 'read_reminders', arguments: {} });
    const before = requests.length;
    await chmod(configurationFile, 0o644);
    assert.equal((await claude.callTool({ name: 'read_reminders', arguments: {} })).isError, true);
    assert.equal(requests.length, before, 'insecure discovery is refused before networking');
    await chmod(configurationFile, 0o600);
    await writeFile(configurationFile, JSON.stringify({ ...configuration, url: 'https://example.com/bridge' }));
    assert.equal((await claude.callTool({ name: 'read_reminders', arguments: {} })).isError, true);
    assert.equal(requests.length, before, 'credentials never go to an external address');
    await rm(configurationFile);
    assert.equal((await claude.callTool({ name: 'change_calendar', arguments: { requestID } })).isError, true);
    assert.equal(requests.length, before, 'disabling the bridge does not replay a change');
  } finally {
    await Promise.all(clients.map(client => client.close()));
    await new Promise(resolve => bridge.close(resolve));
    await rm(directory, { recursive: true, force: true });
  }
});

test('a slow call is reported as still running, with the next step for its kind, never as 3PO unavailable', async () => {
  const directory = await mkdtemp(join(tmpdir(), '3po-mcp-slow-'));
  const token = 'fictional-test-credential-'.repeat(4);
  const calls = [];
  const bridge = http.createServer(async (request, response) => {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const value = JSON.parse(Buffer.concat(chunks));
    response.setHeader('content-type', 'application/json');
    if (value.method === 'tools/list') { response.end(JSON.stringify({ tools: [] })); return; }
    calls.push({ ...value, receivedAt: Date.now() });
    if (value.name === 'about_3po') { response.end(JSON.stringify({ app: '3PO' })); return; }
    // Slower than the adapter waits: the app is running, just not finished.
    setTimeout(() => { if (!response.destroyed) response.end('{}'); }, 1500);
  });
  await new Promise(resolve => bridge.listen(0, '127.0.0.1', resolve));
  const configurationFile = join(directory, 'connection.json');
  await writeFile(configurationFile, JSON.stringify({ url: `http://127.0.0.1:${bridge.address().port}/bridge`, token }), { mode: 0o600 });
  const client = new Client({ name: 'fictional-claude', version: '1' });
  const transport = new StdioClientTransport({ command: process.execPath, args: [fileURLToPath(new URL('../server.mjs', import.meta.url))], env: { PATH: process.env.PATH, THREEPO_MCP_CONNECTION_FILE: configurationFile, THREEPO_MCP_TEST_REPLY_MS: '300' }, stderr: 'pipe' });
  try {
    await client.connect(transport);
    const text = result => result.content[0].text;
    const search = await client.callTool({ name: 'search_mail', arguments: { terms: ['Fictional'], start: '2026-12-01', end: '2026-12-13', folders: ['inbox'] } });
    assert.equal(search.isError, true);
    assert.match(text(search), /did not answer search_mail within 0 seconds/);
    assert.match(text(search), /continue_mail/);
    assert.doesNotMatch(text(search), /External assistants|unavailable/);
    const more = await client.callTool({ name: 'continue_mail', arguments: { retryUnavailable: false } });
    assert.match(text(more), /call continue_mail/);
    const change = await client.callTool({ name: 'change_calendar', arguments: { requestID: '1f6ae9d2-d530-474c-842f-b66edb4ea4d9' } });
    assert.match(text(change), /action_status with the same requestID/);
    assert.match(text(change), /Do not submit it again/);
    const read = await client.callTool({ name: 'read_calendar', arguments: { start: '2026-12-13', end: '2026-12-14' } });
    assert.match(text(read), /did not answer read_calendar/);
    assert.match(text(read), /call it again/);
    const about = await client.callTool({ name: 'about_3po', arguments: {} });
    assert.equal(about.isError, undefined);
    assert.equal(about.structuredContent.app, '3PO');
    // Each call tells 3PO when the adapter stops waiting, so mail reads can stop in time.
    for (const call of calls) {
      assert.equal(typeof call.replyBy, 'number');
      assert.ok(call.replyBy > call.receivedAt && call.replyBy <= call.receivedAt + 300, 'replyBy is the adapter\'s own limit');
    }
  } finally {
    await client.close();
    bridge.closeAllConnections();
    await new Promise(resolve => bridge.close(resolve));
    await rm(directory, { recursive: true, force: true });
  }
});
