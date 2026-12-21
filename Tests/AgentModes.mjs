// Drive the bundled adapter through its normal CLI boundary without using an account.
import { strict as assert } from 'node:assert';
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
const workspace = realpathSync(mkdtempSync(join(tmpdir(), 'whycode-test-')));
try {
  const cli = join(workspace, 'fixture');
  const model = 'gemini-4-carbon-high';
  writeFileSync(cli, `#!/usr/bin/env node
const argv = process.argv;
const model = 'gemini-4-carbon-high';
if (argv.includes('models')) { console.log(model+'\\tCarbon'); process.exit(0) }
const config = JSON.parse(argv[argv.indexOf('--settings')+1]);
const id = require('node:crypto').randomUUID();
const response = JSON.stringify({config, cwd: process.cwd(), auto: argv.includes('--mode'), sandbox: argv.includes('--sandbox'), bypass: argv.includes('--dangerously-skip-permissions')});
console.log(JSON.stringify({event:'init', conversation_id:id,init:{model}}));
const step = (step_index,step_type,state,text_delta,tool_name) => console.log(JSON.stringify({
  event:'step_update',step_update:{step_index,step_type,state,text_delta,tool_name}}));
step(0,'tool','DONE','@steps ["done"]','read_file');
step(1,'agent_response','ACTIVE','@pl');
step(1,'agent_response','DONE','an {"finding":"file","steps":["Edit"]}');
step(2,'tool','ACTIVE','sensitive details','write_file');
step(3,'agent_response','DONE','@steps ["done"]');
step(4,'agent_response','DONE','@board {"board":"fixture","changes":[]}');
console.log(JSON.stringify({event:'result',result:{status:'SUCCESS',response}}));
`, {mode:0o700});
  const task = join(workspace, 'task');
  for (const args of [['init', '-q'], ['worktree', 'add', '--orphan', '-b', 'task', task]]) {
    const git = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], {cwd: workspace, encoding: 'utf8'});
    assert.equal(git.status, 0, git.stderr);
  }
  for (const [mode, folder] of [['support', workspace], ['worker', task], ['task-worker', workspace], ['task-worker', task]]) {
    const run = spawnSync(process.execPath, ['Agents/HarnessLink/whycode-explorer.mjs'], {
      env: {...process.env, CLAUDE_CODEX_LINK_AGY_CLI:cli},
      input:JSON.stringify({ workspace: folder, mode, model, query:'Test', instructions:'Test', progress:mode !== 'support' }),
      timeout:12000, encoding:'utf8'
    });
    assert.equal(run.status, 0, run.stderr + run.stdout);
    const lines = run.stdout.trim().split('\n').map(line => JSON.parse(line));
    const result = lines.pop();
    assert.deepEqual(lines, mode !== 'support' ? [
      {progress:'@plan {"finding":"file","steps":["Edit"]}'}, {edit:true}, {progress:'@steps ["done"]'},
      {progress:'@board {"board":"fixture","changes":[]}'}
    ] : []);
    assert.equal(result.model, model);
    const {config,auto,cwd,sandbox,bypass} = JSON.parse(result.answer);
    assert.equal(config.allowNonWorkspaceAccess, false);
    assert.equal(cwd, folder);
    assert.equal(config.enableTerminalSandbox, mode !== 'task-worker' || folder !== task);
    assert.equal(sandbox, config.enableTerminalSandbox);
    assert.equal(bypass, false);
    assert.equal(config.toolPermission, 'request-review');
    assert.ok(config.permissions.deny.includes('mcp(*)'));
    assert.equal(auto, mode !== 'support');
    if (auto) assert.ok(config.permissions.allow.includes('write_file('+cwd+')'));
    else assert.ok(config.permissions.deny.includes('write_file(*)'));
  }
  for (const [err, expected] of [
    ['Account ineligible: not currently available in your location', 'region'],
    ['AGY_ERROR: {"status":"UNAUTHENTICATED"}', 'sign_in'],
    ['AGY_ERROR: {"status":"RESOURCE_EXHAUSTED"}', 'quota'],
    ['Not authenticated, trying silent auth', 'carbon_unavailable'],
  ]) {
    writeFileSync(cli, [
      '#!/usr/bin/env node',
      'const argv = process.argv;',
      "if (argv.includes('models')) { console.log('gemini-4-carbon-high\\tCarbon'); process.exit(0) }",
      "require('node:fs').writeFileSync(argv[argv.indexOf('--log-file')+1], 'private data ' + " + JSON.stringify(err) + ");",
      "console.log(JSON.stringify({event:'result',result:{status:'ERROR'}}));",
      "process.exitCode = 1;",
    ].join('\n'));
    const run = spawnSync(process.execPath, ['Agents/HarnessLink/whycode-explorer.mjs'], {
      env: {...process.env, CLAUDE_CODEX_LINK_AGY_CLI:cli},
      input:JSON.stringify({ workspace, mode:'support', model, query:'Test', instructions:'Test' }),
      timeout:12000, encoding:'utf8'
    });
    assert.equal(run.status, 1, run.stderr + run.stdout);
    assert.deepEqual(JSON.parse(run.stdout), {error: expected});
  }
  console.log('Antigravity passed: only task worker in linked worktree skips terminal sandbox, support read-only');
} finally { rmSync(workspace, {recursive:true,force:true}) }
