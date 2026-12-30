// Operaciones de git sin dependencias de VS Code.
const { execFile } = require('child_process');
const path = require('path');
const fs = require('fs');

function git(cwd, args) {
  return new Promise((resolve, reject) => {
    execFile('git', ['-C', cwd, ...args], (error, stdout, stderr) =>
      error ? reject(new Error(stderr.trim() || error.message)) : resolve(stdout));
  });
}

/** El primero siempre es el worktree principal. */
function parse(porcelain) {
  return porcelain.split('\n\n').filter(Boolean).map(block => {
    const fields = Object.fromEntries(block.split('\n').map(line => {
      const space = line.indexOf(' ');
      return space < 0 ? [line, true] : [line.slice(0, space), line.slice(space + 1)];
    }));
    const folder = fields.worktree;
    const branch = fields.branch ? fields.branch.replace('refs/heads/', '') : path.basename(folder);
    return { path: folder, branch, bare: !!fields.bare, missing: !!fields.prunable };
  }).filter(w => !w.bare && !w.missing);
}

const list = async repo => parse(await git(repo, ['worktree', 'list', '--porcelain']));

const exists = (repo, ref) => git(repo, ['show-ref', '--verify', '--quiet', ref]).then(() => true, () => false);

/** Usa la rama si ya existe (local o en origin); si no, la crea desde la actual del repositorio principal. */
async function add(repo, branch) {
  await git(repo, ['check-ref-format', '--branch', branch]);
  const folder = path.join(`${repo}.worktrees`, branch.replace(/\//g, '-'));
  const known = await exists(repo, `refs/heads/${branch}`) || await exists(repo, `refs/remotes/origin/${branch}`);
  await git(repo, known ? ['worktree', 'add', folder, branch] : ['worktree', 'add', '-b', branch, folder]);
  return folder;
}

/** No borra la rama. Sin `force`, git se niega si hay cambios sin guardar. */
const remove = (repo, folder, force) => git(repo, ['worktree', 'remove', ...(force ? ['--force'] : []), folder]);

/** Datos de git de una carpeta, o null si no es un repositorio. */
async function describe(folder) {
  try {
    const all = await list(folder);
    const top = (await git(folder, ['rev-parse', '--show-toplevel'])).trim();
    const own = all.find(w => w.path === top);
    return {
      main: all[0].path,
      branch: own?.branch,
      linked: all.indexOf(own) > 0 && fs.realpathSync(folder) === top
    };
  } catch {
    return null;
  }
}

module.exports = { list, add, remove, describe };
