const test = require('node:test');
const assert = require('node:assert');
const { execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const worktrees = require('./worktrees');
const grids = require('./grid');

test('agregar, mover y cerrar agentes del grid', async t => {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'muxboard-tmux-')));
  const other = path.join(root, 'otra # carpeta');
  fs.mkdirSync(other);
  const grid = grids.create(['-L', `muxboard-test-${process.pid}`, '-f', '/dev/null']);
  t.after(async () => {
    await grid.run('kill-server').catch(() => {});
    fs.rmSync(root, { recursive: true, force: true });
  });
  const session = grids.sessionName('mi grid.v1');
  const command = `pwd > '${root}/out';`;

  await grid.add(session, { name: 'api', folder: root, command: '' });
  const pane = await grid.add(session, { name: 'api', folder: other, command });
  for (let i = 0; i < 5; i++) await grid.add(session, { name: 'extra', folder: root, command: '' });
  let agents = await grid.agents(session);
  assert.strictEqual(agents.length, 7);
  assert.deepStrictEqual(agents.slice(0, 2).map(a => [a.name, a.folder]), [['api', root], ['api 2', other]]);
  assert.strictEqual(agents[1].command, command);
  assert.deepStrictEqual(await grid.sessions(), [session]);
  assert.strictEqual(await grid.run('show-options', '-w', '-v', '-t', `=${session}:`, 'window-style'), '',
    'sin fondo de ventana que sombree los paneles inactivos');
  const wait = async () => {
    for (let i = 0; i < 50 && !fs.existsSync(`${root}/out`); i++) await new Promise(r => setTimeout(r, 100));
    return fs.readFileSync(`${root}/out`, 'utf8').trim();
  };
  assert.strictEqual(await wait(), other);

  fs.rmSync(`${root}/out`);
  await grid.move(pane, { name: 'api', folder: root, command });
  assert.strictEqual(await wait(), root);

  await grid.close(pane);
  assert.strictEqual((await grid.agents(session)).length, 6);
  await grid.kill(session);
  assert.strictEqual(await grid.has(session), false);
});

test('crear, listar y borrar worktrees', async t => {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'muxboard-wt-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const repo = path.join(root, 'mi repo');
  const git = (...args) => execFileSync('git', ['-C', repo, ...args], { stdio: 'pipe' });
  fs.mkdirSync(repo);
  git('init', '-q', '-b', 'main');
  git('-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'init');

  const folder = await worktrees.add(repo, 'feature/pagos');
  assert.strictEqual(folder, path.join(`${repo}.worktrees`, 'feature-pagos'));
  assert.deepStrictEqual((await worktrees.list(folder)).map(w => [w.branch, w.path]),
    [['main', repo], ['feature/pagos', folder]]);

  // Cualquier carpeta sirve; solo los worktrees secundarios se pueden borrar.
  assert.deepStrictEqual(await worktrees.describe(folder), { main: repo, branch: 'feature/pagos', linked: true });
  assert.deepStrictEqual(await worktrees.describe(repo), { main: repo, branch: 'main', linked: false });
  assert.strictEqual(await worktrees.describe(root), null);
  fs.mkdirSync(path.join(folder, 'sub'));
  assert.strictEqual((await worktrees.describe(path.join(folder, 'sub'))).linked, false);

  fs.writeFileSync(path.join(folder, 'sin-guardar'), 'x');
  await assert.rejects(worktrees.remove(repo, folder, false));
  await worktrees.remove(repo, folder, true);
  assert.strictEqual((await worktrees.list(repo)).length, 1);

  // La rama se conserva y se puede volver a usar.
  await worktrees.add(repo, 'feature/pagos');
  assert.strictEqual((await worktrees.list(repo)).length, 2);
});
