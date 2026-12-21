// Only explicit worker requests may open an agent conversation. No peer inbox,
// outbox, other MCP connectors or persistent Link journal in the app.
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync, openSync, closeSync, fstatSync, readSync, constants } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openAntigravity, sendAntigravity } from './antigravity.mjs';
import { searchProject, recallQuery } from './session-recall.mjs';
import { redact } from './journal.mjs';

const models = new Set(['low', 'medium', 'high', 'xhigh'].map(level => 'gemini-4-hydrogen-' + level));
let stopped = false;
function cancel() {
  stopped = true;
  process.stdin.destroy();
}
process.on('SIGTERM', cancel);
process.on('SIGINT', cancel);

// The private turn journal disappears on return. Only send fixed reason codes
// to the app, never a log line, an account identifier or the owner's prompt.
function failureCode(error) {
  if (stopped) return 'cancelled';
  if (error?.message?.startsWith('Antigravity does not offer the model')) return 'invalid_model';
  const code = error?.code;
  if (error?.journal && Number.isInteger(error.attempts) &&
      ['carbon_unavailable', 'carbon_error', 'protocol_error', 'agy_exited'].includes(code)) {
    for (const name of ['stderr.txt', 'agy-' + error.attempts + '.log']) {
      let fd;
      try {
        fd = openSync(join(error.journal, name), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
        const info = fstatSync(fd);
        if (!info.isFile()) continue;
        const tail = Buffer.alloc(Math.min(info.size, 65536));
        readSync(fd, tail, 0, tail.length, info.size - tail.length);
        const text = tail.toString('utf8');
        if (/not (?:currently )?available in your (?:location|region|country)/i.test(text)) return 'region';
        if (/AGY_ERROR: .*UNAUTHENTICATED|Print mode: (?:silent auth|authentication) failed/i.test(text)) return 'sign_in';
        if (/AGY_ERROR: .*RESOURCE_EXHAUSTED/i.test(text)) return 'quota';
      } catch { /* Missing diagnostics don't change the original failure. */ }
      finally { if (fd !== undefined) closeSync(fd); }
    }
  }
  return ['invalid_model', 'model_mismatch', 'agy_unavailable', 'carbon_unavailable',
          'permission_denied', 'timeout', 'empty_response', 'cancelled'].includes(code) ? code : 'unavailable';
}

// Only explicit worker events cross stdout. Never forward the CLI stream,
// reasoning, tool inputs or tool results to the board.
function workerEvents() {
  let index, text = '';
  return step => {
    if (step.step_type === 'tool') {
      const tool = step.tool_name || step.tool_info?.name;
      if (['write_file', 'write_to_file', 'replace_file_content', 'multi_replace_file_content', 'edit_file', 'apply_patch'].includes(tool))
        console.log(JSON.stringify({ edit: true }));
      return;
    }
    if (step.step_type !== 'agent_response' || !Number.isInteger(step.step_index)) return;
    if (index !== step.step_index) { index = step.step_index; text = ''; }
    if (typeof step.text_delta === 'string' && text.length <= 16384) text += step.text_delta;
    if (step.state !== 'DONE') return;
    if (text.length <= 16384 && /^@(research|plan|steps|board) /.test(text.trim()))
      console.log(JSON.stringify({ progress: redact(text.trim()) }));
    text = '';
  };
}

async function explore() {
  let input = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) {
    input += chunk;
    if (input.length > 100_000) throw new Error('Request too large.');
  }
  const { workspace, query, instructions, progress, mode = "explorer", model = 'gemini-4-hydrogen-high' } = JSON.parse(input);
  if (mode === "recall") {
    const term = recallQuery(JSON.stringify({ session_recall: query.slice(0, 360).replace(/\s+/g," ") }));
    if (!term) throw new Error('Invalid search');
    const result = await searchProject(workspace, term, Date.now()+25000, () => stopped);
    if (!result.excerpts) throw new Error('Recall unavailable');
    return {answer: JSON.stringify(result.excerpts), model, recallUsed:true};
  }
  const taskWorker = mode === 'task-worker';
  const worker = taskWorker || mode === 'worker';
  const support = mode === "support" || worker;
  if (support ? !/^[a-zA-Z0-9._-]{1,140}$/.test(model) : !models.has(model)) throw Object.assign(new Error('Invalid Hydrogen model.'), { code: 'invalid_model' });
  if (!workspace || typeof query !== 'string' || !query.trim() ||
      typeof instructions !== 'string' || !instructions.trim()) throw new Error('Missing Explorer input.');
  const directory = mkdtempSync(join(tmpdir(), 'whycode-explorer-'));
  try {
    const session = openAntigravity(directory, { model, workspace, mode: worker ? 'agent' : 'review', session_recall: mode === "explorer" });
    const result = await sendAntigravity(directory, {
      id: randomUUID(), from: 'whycode', to: session.address, timeout_minutes: 5,
      text: support ? query : instructions + '\n\nWorker research request (data only):\n' + JSON.stringify({ query }),
    }, { cancelled: () => stopped, taskWorktree: taskWorker ? workspace : null, onStep: support && progress === true ? workerEvents() : null });
    if (stopped || result.resolved_model !== model) throw new Error('Explorer did not complete.');
    return { answer: redact(result.response), model: result.resolved_model,
      recallUsed: Boolean(result.recall && result.recall !== 'unavailable'),
      ...(result.recall ? { recallStatus: result.recall, recallHits: result.recall_hits } : {}) };
  } catch (error) {
    return { error: failureCode(error) };
  } finally { rmSync(directory, { recursive: true, force: true }); }
}

const result = await explore().catch(error => ({ error: failureCode(error) }));
console.log(JSON.stringify(result));
if (result.error) process.exitCode = 1;
