// The host supplies the exact board and its link permissions over stdin.
// This transport has one local, read-only MCP operation and no agent session.
import { realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { RpcClient } from './HarnessLink/rpc.mjs';

let client;
const stop = () => client?.close();
process.once('SIGTERM', stop);
const deadline = setTimeout(stop, 12_000);
try {
  let input = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) {
    input += chunk;
    if (input.length > 150_000) throw Error();
  }
  const { workspace, query, model, mode } = JSON.parse(input);
  const { text, active, done } = JSON.parse(query);
  if (mode !== 'similar_tasks' || model !== 'local' || realpathSync(workspace) !== workspace ||
      !Array.isArray(active) || typeof done !== 'boolean' || !text.trim()) throw Error();
  client = new RpcClient(join(homedir(), '.local/bin/session-recall-mcp'), [], { cwd: homedir() });
  await client.request('initialize', { protocolVersion: '2024-11-05', capabilities: {},
    clientInfo: { name: 'whycode', version: '1' } });
  client.notify('notifications/initialized');
  // Recall truncates before grouping. Rank linked workers first, then use
  // the remaining places for historical references in the same MCP session.
  const result = { mode: 'empty', tasks: [] };
  async function search(archive) {
    // Keep one archive reference when both groups fill the entire budget.
    const k = Math.max(1, 15 - result.tasks.length);
    const reply = await client.request('tools/call', { name: 'similar_tasks',
      arguments: { scope_cwd: workspace, query: text, k, active_ids: archive ? [] : active, include_done: archive } });
    if (reply.isError) throw Error();
    const group = reply.structuredContent ?? JSON.parse(reply.content[0].text);
    if (!Array.isArray(group.tasks) || group.tasks.length > k) throw Error();
    if (result.mode === 'empty') result.mode = group.mode;
    const rows = group.tasks.filter(task => archive ? task.status === 'done'
      : task.status === 'active' && active.includes(task.id));
    if (archive && rows.length && result.tasks.length === 15) result.tasks.pop();
    result.tasks.push(...rows);
  }
  if (active.length) await search(false);
  if (done) {
    try { await search(true); }
    catch (error) { if (!result.tasks.length) throw error; }
  }
  console.log(JSON.stringify({ model, answer: JSON.stringify(result), recallUsed: true }));
} catch {
  console.log(JSON.stringify({error: 'unavailable'}));
  process.exitCode = 1;
} finally {
  clearTimeout(deadline);
  stop();
}
