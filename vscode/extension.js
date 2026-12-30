const vscode = require('vscode');
const { execFile } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const worktrees = require('./worktrees');
const grids = require('./grid');

const grid = grids.create(process.env.MUXBOARD_SOCKET ? ['-L', process.env.MUXBOARD_SOCKET] : []);

const realPath = p => { try { return fs.realpathSync(p); } catch { return p; } };

/** Workspace propio: la primera carpeta es fija, así cambiar la segunda no recarga la ventana. */
const workspaceFile = context => path.join(context.globalStorageUri.fsPath, 'muxboard.code-workspace');
const inWorkspace = context => !!vscode.workspace.workspaceFile
  && realPath(vscode.workspace.workspaceFile.fsPath) === realPath(workspaceFile(context));
const shownFolder = context => inWorkspace(context) ? vscode.workspace.workspaceFolders?.[1]?.uri.fsPath : undefined;
const currentGrid = context => context.globalState.get('session') ?? 'agentes';

/** La app es opcional: solo aporta sus sesiones guardadas. */
function app(args) {
  const bundle = vscode.workspace.getConfiguration('muxboard').get('appPath').replace(/^~/, os.homedir());
  const binary = path.join(bundle, 'Contents/MacOS/Muxboard');
  return new Promise((resolve, reject) => {
    execFile(binary, args, (error, stdout) =>
      error ? reject(new Error(stdout.trim() || error.message)) : resolve(stdout));
  });
}

const templates = () => app(['--list-sessions']).then(out => out.split('\n').filter(Boolean), () => []);

/** Pone el código de la carpeta a la izquierda sin tocar las terminales. */
async function showFolder(context, folder) {
  const uri = vscode.Uri.file(folder);
  if (inWorkspace(context)) {
    const shown = shownFolder(context);
    if (shown && realPath(shown) === realPath(folder)) return;
    vscode.workspace.updateWorkspaceFolders(1, vscode.workspace.workspaceFolders.length - 1, { uri });
    return;
  }
  // La primera vez se abre aparte para no cerrar nada de la ventana actual.
  const anchor = path.join(context.globalStorageUri.fsPath, 'Muxboard');
  fs.mkdirSync(anchor, { recursive: true });
  const file = workspaceFile(context);
  fs.writeFileSync(file, JSON.stringify({ folders: [{ path: anchor }, { path: folder }] }, null, 2));
  await vscode.commands.executeCommand('vscode.openFolder', vscode.Uri.file(file), { forceNewWindow: true });
}

const gridTerminal = () => vscode.window.terminals.find(t => t.name.startsWith('Grid: '));

/** Conecta el grid actual a la derecha; una sesión guardada en la app se crea si hace falta. */
async function showGrid(context) {
  const session = currentGrid(context);
  const open = gridTerminal();
  if (open?.name === `Grid: ${session}`) return open.show(true);
  if (!await grid.has(session)) {
    const template = (await templates()).find(name => grids.sessionName(name) === session);
    if (!template) return;
    const script = await app(['--script', template]);
    const file = path.join(context.globalStorageUri.fsPath, 'grid.sh');
    // La terminal de abajo se conecta después; aquí solo se crea la sesión.
    fs.writeFileSync(file, script.replace(/^tm attach-session.*$/gm, ':'), { mode: 0o700 });
    await new Promise((resolve, reject) => execFile('/bin/bash', [file], { env: { ...process.env, TMUX: '', LC_ALL: 'en_US.UTF-8' } },
      error => error ? reject(new Error('No se pudo crear el grid.')) : resolve())
      // Si algo falla el script espera un Enter: sin entrada, termina.
      .stdin.end());
  }
  open?.dispose();
  // Código a la izquierda, agentes a la derecha.
  if (vscode.window.tabGroups.all.length < 2) {
    await vscode.commands.executeCommand('vscode.setEditorLayout', { orientation: 0, groups: [{ size: 0.5 }, { size: 0.5 }] });
  }
  vscode.window.createTerminal({
    name: `Grid: ${session}`,
    ...grid.attach(session),
    env: { TMUX: null, LC_ALL: 'en_US.UTF-8' },
    location: { viewColumn: vscode.ViewColumn.Two },
    isTransient: true
  }).show();
  // Bloqueado, los archivos siguen abriendo a la izquierda aunque estés en el grid.
  await new Promise(resolve => setTimeout(resolve, 500));
  await vscode.commands.executeCommand('workbench.action.lockEditorGroup');
}

class Tree {
  constructor(context) {
    this.context = context;
    this.changed = new vscode.EventEmitter();
    this.onDidChangeTreeData = this.changed.event;
  }

  refresh() { this.changed.fire(); }

  folders() { return this.context.globalState.get('folders') ?? []; }

  save(folders) { return this.context.globalState.update('folders', [...new Set(folders)]); }

  add(...folders) { return this.save([...this.folders(), ...folders.map(realPath)]); }

  discard(folder) { return this.save(this.folders().filter(f => f !== folder)); }

  async getChildren(element) {
    // Sin confianza no se ejecuta git ni tmux sobre las carpetas.
    if (!vscode.workspace.isTrusted) return [];
    const current = currentGrid(this.context);
    if (!element) {
      return [
        { section: 'grids', label: 'Grids' },
        { section: 'agents', label: `Agentes de "${current}"` },
        { section: 'folders', label: 'Carpetas' }
      ];
    }
    if (element.section === 'grids') {
      const running = await grid.sessions();
      const names = [...new Set([...running, ...(await templates()).map(grids.sessionName), current])];
      return names.map(session => ({ session, running: running.includes(session), current: session === current }));
    }
    if (element.section === 'agents') return grid.agents(current);
    if (element.section === 'folders') {
      return Promise.all(this.folders().filter(f => fs.existsSync(f)).map(async folder =>
        ({ path: folder, name: path.basename(folder), git: await worktrees.describe(folder) })));
    }
    return [];
  }

  getTreeItem(element) {
    if (element.section) {
      const item = new vscode.TreeItem(element.label, vscode.TreeItemCollapsibleState.Expanded);
      item.id = element.section;
      item.contextValue = element.section;
      return item;
    }
    if (element.session) {
      const item = new vscode.TreeItem(element.session);
      item.iconPath = new vscode.ThemeIcon(element.current ? 'check' : 'layout');
      item.description = element.running ? '● corriendo' : 'apagado';
      item.contextValue = element.running ? 'gridRunning' : 'grid';
      item.command = { command: 'muxboard.openGrid', title: 'Ver este grid', arguments: [element] };
      return item;
    }
    const folder = element.pane ? element.folder : element.path;
    const shown = shownFolder(this.context);
    const current = !!shown && realPath(shown) === realPath(folder);
    const item = new vscode.TreeItem(element.name);
    const icon = element.pane ? 'hubot' : element.git?.linked ? 'git-branch' : 'folder';
    item.iconPath = new vscode.ThemeIcon(icon, current ? new vscode.ThemeColor('charts.yellow') : undefined);
    item.description = element.pane ? path.basename(folder) : element.git?.branch;
    item.tooltip = folder;
    item.contextValue = element.pane ? 'agent' : element.git?.linked ? 'linked' : element.git ? 'git' : 'folder';
    item.command = element.pane
      ? { command: 'muxboard.focusAgent', title: 'Ir a este agente', arguments: [element] }
      : { command: 'muxboard.open', title: 'Ver esta carpeta', arguments: [element] };
    return item;
  }
}

async function pickFolder(tree, title) {
  const other = '$(folder-opened) Elegir otra carpeta…';
  const items = [...tree.folders().map(f => ({ label: path.basename(f), description: f, folder: f })), { label: other }];
  const picked = await vscode.window.showQuickPick(items, { title, placeHolder: 'Carpeta del agente' });
  if (!picked) return;
  if (picked.folder) return picked.folder;
  const chosen = await vscode.window.showOpenDialog({ canSelectFolders: true, canSelectFiles: false });
  if (!chosen) return;
  await tree.add(chosen[0].fsPath);
  return realPath(chosen[0].fsPath);
}

async function pickCommand() {
  const picked = await vscode.window.showQuickPick(
    vscode.workspace.getConfiguration('muxboard').get('commands')
      .map(command => ({ label: command || 'Terminal libre', command })),
    { placeHolder: '¿Qué agente? (Enter para el primero)' });
  return picked?.command;
}

async function askTrust() {
  const answer = await vscode.window.showWarningMessage(
    'Muxboard necesita que confíes en esta ventana (está en Modo restringido) para abrir el grid.', 'Confiar…');
  if (answer) await vscode.commands.executeCommand('workbench.trust.manage');
}

async function activate(context) {
  const tree = new Tree(context);
  const view = vscode.window.createTreeView('muxboard.worktrees', { treeDataProvider: tree });
  fs.mkdirSync(context.globalStorageUri.fsPath, { recursive: true });

  const command = (name, action) => vscode.commands.registerCommand(`muxboard.${name}`, async (...args) => {
    try {
      if (!vscode.workspace.isTrusted) return askTrust();
      await action(...args);
    } catch (error) {
      vscode.window.showErrorMessage(error.message);
    }
    tree.refresh();
  });

  const select = async session => {
    await context.globalState.update('session', session);
    await showGrid(context);
  };

  // En otra ventana, el grid aparece al abrirse el espacio Muxboard.
  const reveal = async (session, folder) => {
    await context.globalState.update('session', session);
    if (folder && realPath(folder) !== realPath(os.homedir())) await showFolder(context, folder);
    if (inWorkspace(context)) await showGrid(context);
  };

  const button = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 1000);
  button.text = '$(folder-library) Proyectos';
  button.tooltip = 'Mostrar el panel de Muxboard';
  button.command = 'muxboard.worktrees.focus';
  button.show();

  // Los agentes cambian de carpeta por su cuenta.
  const timer = setInterval(() => { if (view.visible) tree.refresh(); }, 5000);

  context.subscriptions.push(
    button,
    view,
    { dispose: () => clearInterval(timer) },
    view.onDidChangeVisibility(() => tree.refresh()),
    vscode.workspace.onDidChangeWorkspaceFolders(() => tree.refresh()),
    command('refresh', () => {}),
    command('open', w => showFolder(context, w.path)),
    command('showGrid', () => showGrid(context)),
    command('openGrid', g => select(g.session)),

    command('newGrid', async () => {
      const name = await vscode.window.showInputBox({ prompt: 'Nombre del grid nuevo' });
      if (!name?.trim()) return;
      const session = grids.sessionName(name);
      const folder = await pickFolder(tree, `Primer agente de "${session}"`);
      if (!folder) return;
      const chosen = await pickCommand();
      if (chosen === undefined) return;
      await grid.add(session, { name: path.basename(folder), folder, command: chosen });
      await reveal(session, folder);
    }),

    // Desde una carpeta abre el agente ahí; desde "Agentes" pregunta la carpeta.
    command('addAgent', async (item, preset) => {
      const session = currentGrid(context);
      const folder = item?.path ?? await pickFolder(tree, `Nuevo agente en "${session}"`);
      if (!folder) return;
      const chosen = preset ?? await pickCommand();
      if (chosen === undefined) return;
      await grid.add(session, { name: path.basename(folder), folder, command: chosen });
      await reveal(session, folder);
    }),

    command('moveAgent', async agent => {
      const folder = await pickFolder(tree, `Mover "${agent.name}" (reinicia el agente)`);
      if (!folder) return;
      const chosen = agent.command || await pickCommand();
      if (chosen === undefined) return;
      await grid.move(agent.pane, { name: path.basename(folder), folder, command: chosen });
      await reveal(currentGrid(context), folder);
    }),

    command('closeAgent', async agent => {
      const ok = await vscode.window.showWarningMessage(`¿Cerrar el agente "${agent.name}"?`, { modal: true }, 'Cerrar');
      if (ok) await grid.close(agent.pane);
    }),

    command('killGrid', async g => {
      const ok = await vscode.window.showWarningMessage(
        `¿Terminar el grid "${g.session}"? Cierra todos sus agentes.`, { modal: true }, 'Terminar');
      if (ok) await grid.kill(g.session);
    }),

    command('focusAgent', async agent => {
      await grid.focus(agent.pane);
      // La carpeta de usuario es demasiado grande para abrirla en el editor.
      await reveal(currentGrid(context), agent.folder);
      gridTerminal()?.show();
    }),

    command('addFolder', async () => {
      const last = tree.folders().at(-1);
      const picked = await vscode.window.showOpenDialog({
        canSelectFolders: true, canSelectFiles: false, canSelectMany: true, openLabel: 'Agregar a la lista',
        defaultUri: last ? vscode.Uri.file(path.dirname(last)) : undefined
      });
      if (picked) await tree.add(...picked.map(uri => uri.fsPath));
    }),

    command('addCurrent', async () => {
      const anchor = realPath(context.globalStorageUri.fsPath);
      const opened = (vscode.workspace.workspaceFolders ?? [])
        .map(f => f.uri.fsPath).filter(f => !realPath(f).startsWith(anchor));
      if (!opened.length) throw new Error('Esta ventana no tiene carpetas abiertas.');
      await tree.add(...opened);
    }),

    command('create', async w => {
      const branch = await vscode.window.showInputBox({
        title: `Nuevo worktree de ${path.basename(w.git.main)}`,
        prompt: 'Nombre de la rama (si no existe, se crea desde la rama actual del repositorio)'
      });
      if (!branch?.trim()) return;
      const folder = await worktrees.add(w.git.main, branch.trim());
      await tree.add(folder);
      await showFolder(context, folder);
    }),

    command('discard', w => tree.discard(w.path)),

    command('remove', async w => {
      const running = await grid.sessions();
      const all = (await Promise.all(running.map(grid.agents))).flat();
      const busy = all.filter(a => realPath(a.folder).startsWith(realPath(w.path)));
      if (busy.length) throw new Error(`Hay agentes trabajando ahí: ${busy.map(a => a.name).join(', ')}.`);
      const ok = await vscode.window.showWarningMessage(
        `¿Borrar el worktree "${w.name}"?`,
        { modal: true, detail: `Se borra la carpeta ${w.path}. La rama se conserva.` },
        'Borrar');
      if (!ok) return;
      try {
        await worktrees.remove(w.git.main, w.path, false);
      } catch (error) {
        const force = await vscode.window.showWarningMessage(
          `Git no quiso borrar "${w.name}".`,
          { modal: true, detail: `${error.message}\n\nForzar pierde los cambios sin commit.` },
          'Forzar borrado');
        if (!force) return;
        await worktrees.remove(w.git.main, w.path, true);
      }
      await tree.discard(w.path);
    })
  );

  if (!inWorkspace(context)) return;
  const start = async () => {
    try {
      await vscode.commands.executeCommand('muxboard.worktrees.focus');
      // Al abrir la ventana solo se conecta a lo que ya corre.
      if (await grid.has(currentGrid(context))) await showGrid(context);
    } catch (error) {
      vscode.window.showErrorMessage(error.message);
    }
    tree.refresh();
  };
  if (vscode.workspace.isTrusted) return start();
  context.subscriptions.push(vscode.workspace.onDidGrantWorkspaceTrust(start));
  askTrust();
}

module.exports = { activate };
