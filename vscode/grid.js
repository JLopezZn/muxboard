// Manejo del grid de agentes en tmux, sin dependencias de VS Code.
const { execFile } = require('child_process');
const fs = require('fs');

const binary = ['/opt/homebrew/bin/tmux', '/usr/local/bin/tmux', '/usr/bin/tmux'].find(p => fs.existsSync(p));

const STYLE = [
  ['pane-border-status', 'top'],
  ['pane-border-format', '#[fg=colour16,bg=colour226,bold] #{@agent} #[default]'],
  // Sin fondo de ventana: tmux no lo aplica al panel activo y los demás se ven sombreados.
  ['window-style', null],
  ['pane-border-style', 'bg=colour234,fg=colour240'],
  ['pane-active-border-style', 'bg=colour234,fg=colour39']
];

/** Mismo saneado que la app: tmux no admite "." ni ":" en nombres de sesión. */
const sessionName = name => name.trim().replace(/[.:\s]/g, '-');

function create(socket = []) {
  const run = (...args) => new Promise((resolve, reject) => {
    if (!binary) return reject(new Error('No encontré tmux. Instálalo con: brew install tmux'));
    const env = { ...process.env, LC_ALL: 'en_US.UTF-8' };
    delete env.TMUX;
    execFile(binary, ['-u', ...socket, ...args], { env }, (error, stdout, stderr) =>
      error ? reject(new Error(stderr.trim() || error.message)) : resolve(stdout.replace(/\n$/, '')));
  });

  const target = session => `=${session}:`;
  // tmux interpreta "#" en -c y un ";" final como separador de comandos.
  const literalFolder = folder => folder.replace(/#/g, '##');

  const has = session => run('has-session', '-t', `=${session}`).then(() => true, () => false);

  /** Sesiones que son grids de agentes (algún panel tiene nombre). */
  async function sessions() {
    const out = await run('list-panes', '-a', '-F', '#{session_name}\t#{@agent}').catch(() => '');
    return [...new Set(out.split('\n').map(line => line.split('\t')).filter(f => f[1]).map(f => f[0]))];
  }

  async function agents(session) {
    const out = await run('list-panes', '-s', '-t', target(session), '-F',
      '#{pane_id}\t#{@agent}\t#{pane_current_path}\t#{@cmd}').catch(() => '');
    return out.split('\n').filter(Boolean).map(line => {
      const [pane, name, folder, command] = line.split('\t');
      return { pane, name: name || pane, folder, command };
    });
  }

  async function start(pane, command) {
    const literal = command.replace(/;$/, '\\;');
    await run('set-option', '-p', '-t', pane, '@cmd', literal);
    if (!command) return;
    await run('send-keys', '-t', pane, '-l', '--', literal);
    await run('send-keys', '-t', pane, 'Enter');
  }

  /** Agrega un agente; si el grid no existe, lo crea. */
  async function add(session, { name, folder, command }) {
    const taken = new Set((await agents(session)).map(a => a.name));
    let label = name;
    for (let n = 2; taken.has(label); n++) label = `${name} ${n}`;
    const print = ['-P', '-F', '#{pane_id}', '-c', literalFolder(folder)];
    let pane;
    if (await has(session)) {
      // Reparte antes de dividir para que siempre quepa uno más.
      await run('select-layout', '-t', target(session), 'tiled');
      pane = await run('split-window', '-t', target(session), ...print);
      await run('select-layout', '-t', target(session), 'tiled');
    } else {
      pane = await run('new-session', '-d', '-s', session, '-x', '200', '-y', '50', ...print);
      await run('set-option', '-t', target(session), 'mouse', 'on');
      await run('set-option', '-t', target(session), 'status-style', 'bg=colour236,fg=colour252');
      for (const [option, value] of STYLE) {
        if (value === null) await run('set-option', '-w', '-u', '-t', target(session), option);
        else await run('set-option', '-w', '-t', target(session), option, value);
      }
    }
    await run('set-option', '-p', '-t', pane, '@agent', label);
    await start(pane, command);
    return pane;
  }

  /** Cierra lo que corre en el cuadro y vuelve a empezar en otra carpeta. */
  async function move(pane, { name, folder, command }) {
    await run('respawn-pane', '-k', '-t', pane, '-c', literalFolder(folder));
    await run('set-option', '-p', '-t', pane, '@agent', name);
    await start(pane, command);
  }

  async function close(pane) {
    const window = await run('display-message', '-p', '-t', pane, '#{window_id}');
    await run('kill-pane', '-t', pane);
    await run('select-layout', '-t', window, 'tiled').catch(() => {});
  }

  async function focus(pane) {
    await run('select-window', '-t', pane);
    await run('select-pane', '-t', pane);
  }

  const kill = session => run('kill-session', '-t', `=${session}`);

  /** Argumentos para conectar una terminal al grid. */
  const attach = session => ({ shellPath: binary, shellArgs: ['-u', ...socket, 'attach-session', '-t', target(session)] });

  return { has, sessions, agents, add, move, close, focus, kill, attach, run };
}

module.exports = { create, sessionName };
