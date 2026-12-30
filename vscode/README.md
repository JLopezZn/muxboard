---
type: guide
title: Muxboard Proyectos
description: Extensión de VS Code para cambiar entre carpetas o worktrees y abrir sus agentes.
resource: muxboard/vscode/README.md
tags: [vscode, worktrees, tmux, agentes]
timestamp: 2026-12-29T16:00:00-06:00
---

# Muxboard Proyectos

Panel en VS Code para manejar el grid de agentes y ver el código de cada proyecto. La app Muxboard es opcional: si está instalada, sus sesiones guardadas aparecen en **Grids**.

```
./install.sh   # empaqueta e instala la extensión
node --test    # pruebas de tmux y git
```

## Uso

Manual con capturas: [`../manual/index.html`](../manual/index.html) (ábrelo en el navegador).

Clic en **Proyectos** en la barra de estado.

| Sección | Qué hace |
|---|---|
| **Grids** | Clic muestra ese grid a la derecha. **+** crea otro; el bote de basura lo termina. |
| **Agentes** | Clic enfoca el cuadro y muestra su código. **+** agrega uno; el icono de carpeta lo mueve (reinicia el agente); **✕** lo cierra. |
| **Carpetas** | Clic muestra su código. **+** en una carpeta abre ahí un agente; **✕** la quita de la lista sin borrar nada. |

La primera vez se abre la ventana del espacio Muxboard, con el código a la izquierda y el grid a la derecha. Ahí los clics no recargan la ventana ni detienen agentes.

El espacio tiene una primera carpeta fija llamada `Muxboard`: VS Code recarga la ventana si cambia la primera, así que la que se intercambia es la segunda. La carpeta de usuario nunca se abre en el editor.

Los comandos que se ofrecen al agregar un agente se cambian en el ajuste `muxboard.commands`.

Si VS Code abre la ventana en **Modo restringido**, hay que confiar en ella. Para que no pregunte por cada carpeta, confía en la carpeta que las contiene (**Workspaces: Manage Workspace Trust**).

Con clic derecho en un repositorio git puedes crear un worktree (`<repo>.worktrees/<rama>`) o borrar uno (elimina su carpeta, conserva la rama).
